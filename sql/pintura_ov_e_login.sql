-- =====================================================
-- PINTURA COMPARADA COM A OV + LOGIN COM PIN PRÓPRIO (2026-12-22)
-- Correr uma vez no SQL Editor do Supabase (projeto mtg1-picking).
-- Pode correr-se outra vez sem perder nada. Não altera planos, separações,
-- entregas nem stock.
-- =====================================================

-- ---------- 1. PINTURA: quanto pede cada OV e quanto já foi entregue ----------
create table if not exists pintura_pedido_ov (
  ov            text not null,
  modelo        text not null,               -- como está nos planos, sem espaços e em maiúsculas
  pedido        numeric not null,            -- soma das linhas da OV no SAP
  atualizado_em timestamptz not null default now(),
  primary key (ov, modelo)
);
alter table pintura_pedido_ov enable row level security;
drop policy if exists "ler pintura_pedido_ov" on pintura_pedido_ov;
create policy "ler pintura_pedido_ov" on pintura_pedido_ov for select using (true);
revoke insert, update, delete on pintura_pedido_ov from anon, authenticated;
grant select on pintura_pedido_ov to anon, authenticated;

create or replace function public.importar_pedidos_ov(p_linhas jsonb)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  insert into pintura_pedido_ov (ov, modelo, pedido, atualizado_em)
  select l->>'ov', l->>'modelo', (l->>'pedido')::numeric, now()
    from jsonb_array_elements(coalesce(p_linhas, '[]'::jsonb)) l
   where (l->>'pedido')::numeric > 0
  on conflict (ov, modelo) do update set pedido = excluded.pedido, atualizado_em = now();
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.importar_pedidos_ov(jsonb) from public;
grant execute on function public.importar_pedidos_ov(jsonb) to anon;

-- Entregue na hora: o maior entre o que está na app e o que está no Excel
create or replace view pintura_ov with (security_invoker = on) as
select o.ov, o.modelo, o.pedido,
       greatest(coalesce(a.q, 0), coalesce(x.q, 0)) as entregue
  from pintura_pedido_ov o
  left join (select ltrim(trim(i.ov), '0') as ov, upper(regexp_replace(i.model, '\s+', '', 'g')) as modelo, sum(i.qty_entregue) as q
               from plan_items i join plans p on p.id = i.plan_id
              where p.tipo = 'pintura' group by 1, 2) a on a.ov = o.ov and a.modelo = o.modelo
  left join (select ltrim(trim(e.ov), '0') as ov, upper(regexp_replace(e.modelo, '\s+', '', 'g')) as modelo, sum(e.quantidade) as q
               from entregas_excel e group by 1, 2) x on x.ov = o.ov and x.modelo = o.modelo;
grant select on pintura_ov to anon, authenticated;

-- ---------- 2. LOGIN: cada um cria o seu PIN de 4 números ----------
-- Os PIN ficam cifrados e só as funções abaixo lhes tocam. O PIN dos
-- administradores abre também os perfis dos operadores.
create table if not exists picking_perfis (
  utilizador text primary key,
  papel      text not null check (papel in ('admin','operador','serralheiro','consulta')),
  parque     text,                           -- nome na app do parque
  pin_hash   text,
  criado_em  timestamptz,
  criar_ate  timestamptz                     -- até quando o próprio pode criar o PIN
);
create table if not exists picking_sessoes (
  token_hash text primary key,
  utilizador text not null references picking_perfis(utilizador) on delete cascade,
  por_admin  text,                           -- quando foi um administrador a entrar com o PIN dele
  aparelho   text,
  criado_em  timestamptz not null default now(),
  expira_em  timestamptz not null default now() + interval '180 days'
);
create table if not exists picking_aparelhos (
  aparelho  text primary key,
  criado_em timestamptz not null default now()
);
create table if not exists picking_tentativas (
  id        bigserial primary key,
  aparelho  text not null,
  conhecido boolean not null,
  em        timestamptz not null default now()
);
create index if not exists picking_tentativas_em on picking_tentativas (em);
alter table picking_perfis     enable row level security;
alter table picking_sessoes    enable row level security;
alter table picking_aparelhos  enable row level security;
alter table picking_tentativas enable row level security;
revoke all on picking_perfis, picking_sessoes, picking_aparelhos, picking_tentativas from anon, authenticated;

insert into picking_perfis (utilizador, papel, parque, criar_ate) values
  ('adminbp',  'admin',       'Admin BP', now() + interval '60 days'),
  ('adminpc',  'admin',       'Admin PC', now() + interval '60 days'),
  ('Carmona',  'operador',    'Carmona',  now() + interval '60 days'),
  ('Deepak',   'operador',    'Deepak',   now() + interval '60 days'),
  ('Bruno',    'operador',    null,       now() + interval '60 days'),
  ('Custódio', 'operador',    null,       now() + interval '60 days'),
  ('Emerson',  'serralheiro', null,       now() + interval '60 days'),
  ('Nuno',     'serralheiro', null,       now() + interval '60 days'),
  ('GP',       'consulta',    'GP',       null)
on conflict (utilizador) do nothing;

create or replace function public.picking_hash(p text) returns text
language sql immutable set search_path = public, extensions as $$
  select encode(extensions.digest(p, 'sha256'), 'hex');
$$;

-- 4 números dão só 10 000 hipóteses: quem falha muito fica à espera. Um
-- aparelho onde já se entrou tem a sua própria conta, para alguém de fora não
-- conseguir bloquear os tablets do armazém.
create or replace function public.picking_bloqueado(p_aparelho text) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_conhecido boolean := exists (select 1 from picking_aparelhos where aparelho = p_aparelho);
begin
  if p_aparelho = 'parque' then
    return (select count(*) from picking_tentativas where aparelho = 'parque' and em > now() - interval '24 hours') >= 60;
  end if;
  if (select count(*) from picking_tentativas where aparelho = p_aparelho and em > now() - interval '5 minutes') >= 8
     or (select count(*) from picking_tentativas where aparelho = p_aparelho and em > now() - interval '24 hours') >= 40 then
    return true;
  end if;
  return not v_conhecido and
    (select count(*) from picking_tentativas where not conhecido and aparelho <> 'parque' and em > now() - interval '24 hours') >= 30;
end $$;

create or replace function public.picking_falhou(p_aparelho text) returns void
language sql security definer set search_path = public as $$
  delete from picking_tentativas where em < now() - interval '7 days';
  insert into picking_tentativas (aparelho, conhecido)
  values (p_aparelho, exists (select 1 from picking_aparelhos where aparelho = p_aparelho));
$$;

-- 'proprio', o nome do administrador, ou vazio
create or replace function public.picking_confere(p_utilizador text, p_pin text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v picking_perfis; v_adm text;
begin
  select * into v from picking_perfis where utilizador = p_utilizador;
  if not found or p_pin !~ '^[0-9]{4}$' then return null; end if;
  if v.pin_hash is not null and v.pin_hash = extensions.crypt(p_pin, v.pin_hash) then return 'proprio'; end if;
  if v.papel <> 'admin' then
    select utilizador into v_adm from picking_perfis
     where papel = 'admin' and pin_hash is not null and pin_hash = extensions.crypt(p_pin, pin_hash) limit 1;
    return v_adm;
  end if;
  return null;
end $$;

create or replace function public.picking_abrir_sessao(p_utilizador text, p_por text, p_aparelho text, p_registar boolean) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v_token text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  delete from picking_sessoes where expira_em < now();
  insert into picking_sessoes (token_hash, utilizador, por_admin, aparelho) values (picking_hash(v_token), p_utilizador, p_por, p_aparelho);
  if p_registar then insert into picking_aparelhos (aparelho) values (p_aparelho) on conflict do nothing; end if;
  return json_build_object('estado', 'ok', 'token', v_token);
end $$;

create or replace function public.picking_entrar(p_utilizador text, p_pin text, p_aparelho text) returns json
language plpgsql security definer set search_path = public as $$
declare v picking_perfis; v_quem text; v_ap text := left(coalesce(nullif(p_aparelho, ''), 'sem'), 64);
begin
  perform pg_advisory_xact_lock(hashtextextended('picking_login', 0));
  if v_ap = 'parque' then v_ap := 'sem'; end if;
  select * into v from picking_perfis where utilizador = p_utilizador;
  if not found then return json_build_object('estado', 'errado'); end if;
  -- Consulta sem PIN definido: entra como até aqui
  if v.papel = 'consulta' and v.pin_hash is null and coalesce(p_pin, '') = '' then
    return picking_abrir_sessao(v.utilizador, null, v_ap, false);
  end if;
  if picking_bloqueado(v_ap) then return json_build_object('estado', 'bloqueado'); end if;
  v_quem := picking_confere(v.utilizador, coalesce(p_pin, ''));
  if v_quem is not null then
    return picking_abrir_sessao(v.utilizador, nullif(v_quem, 'proprio'), v_ap, true);
  end if;
  perform picking_falhou(v_ap);
  if v.pin_hash is null and v.papel <> 'consulta' then
    return json_build_object('estado', case when v.criar_ate > now() then 'criar' else 'sem_pin' end, 'reposto', v.criado_em is not null);
  end if;
  return json_build_object('estado', 'errado');
end $$;

create or replace function public.picking_pin_fraco(p_pin text) returns boolean
language sql immutable as $$
  select p_pin !~ '^[0-9]{4}$' or p_pin ~ '^(.)\1{3}$' or p_pin in ('1234', '4321', '0123');
$$;

create or replace function public.picking_criar_pin(p_utilizador text, p_pin text, p_aparelho text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v picking_perfis; v_ap text := left(coalesce(nullif(p_aparelho, ''), 'sem'), 64);
begin
  perform pg_advisory_xact_lock(hashtextextended('picking_login', 0));
  select * into v from picking_perfis where utilizador = p_utilizador for update;
  if not found or v.papel = 'consulta' or v.pin_hash is not null or v.criar_ate is null or v.criar_ate < now() then
    return json_build_object('estado', 'recusado');
  end if;
  if picking_pin_fraco(coalesce(p_pin, '')) then return json_build_object('estado', 'fraco'); end if;
  update picking_perfis set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 8)), criado_em = now(), criar_ate = null
   where utilizador = v.utilizador;
  return picking_abrir_sessao(v.utilizador, null, v_ap, true);
end $$;

-- Quem fez este pedido (a app manda a sessão no cabeçalho x-sessao)
create or replace function public.picking_sessao() returns picking_sessoes
language sql stable security definer set search_path = public as $$
  select s.* from picking_sessoes s
   where s.token_hash = picking_hash(coalesce(nullif(current_setting('request.headers', true), '')::json ->> 'x-sessao', ''))
     and s.expira_em > now();
$$;

create or replace function public.picking_quem() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('utilizador', (s).utilizador) from (select picking_sessao() as s) q;
$$;

create or replace function public.picking_sair() returns void
language sql security definer set search_path = public as $$
  delete from picking_sessoes where token_hash = (picking_sessao()).token_hash;
$$;

create or replace function public.picking_exige_admin() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from picking_perfis where utilizador = (picking_sessao()).utilizador and papel = 'admin') then
    raise exception 'so_admin';
  end if;
end $$;

create or replace function public.picking_pins_estado() returns json
language plpgsql stable security definer set search_path = public as $$
begin
  perform picking_exige_admin();
  return (select json_agg(json_build_object('utilizador', utilizador, 'papel', papel, 'tem_pin', pin_hash is not null,
                                            'criado_em', criado_em, 'criar_ate', criar_ate) order by utilizador) from picking_perfis);
end $$;

-- Esqueceu-se do PIN: o administrador repõe e a pessoa cria outro (3 dias)
create or replace function public.picking_repor_pin(p_utilizador text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform picking_exige_admin();
  if p_utilizador = (picking_sessao()).utilizador then raise exception 'proprio'; end if;
  update picking_perfis
     set pin_hash = null, criado_em = coalesce(criado_em, now()),
         criar_ate = case when papel = 'consulta' then null else now() + interval '3 days' end
   where utilizador = p_utilizador;
  delete from picking_sessoes where utilizador = p_utilizador;
end $$;

-- Perfil de consulta (várias pessoas): o PIN é posto pelo administrador
create or replace function public.picking_definir_pin_consulta(p_utilizador text, p_pin text) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform picking_exige_admin();
  if picking_pin_fraco(coalesce(p_pin, '')) then return json_build_object('estado', 'fraco'); end if;
  update picking_perfis set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 8)), criado_em = now()
   where utilizador = p_utilizador and papel = 'consulta';
  if not found then return json_build_object('estado', 'recusado'); end if;
  delete from picking_sessoes where utilizador = p_utilizador;
  return json_build_object('estado', 'ok');
end $$;

-- Quem vem da app do parque com a sessão aberta entra aqui sem PIN
create or replace function public.picking_entrar_parque(p_aparelho text) returns json
language plpgsql security definer set search_path = public as $$
declare v_utilizador text; v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
begin
  select utilizador into v_utilizador from picking_perfis
   where parque is not null and v_email = replace(lower(parque), ' ', '.') || '@warehouse.local';
  if v_utilizador is null then return json_build_object('estado', 'errado'); end if;
  return picking_abrir_sessao(v_utilizador, null, left(coalesce(p_aparelho, 'sem'), 64), false);
end $$;

-- A app do parque passa a aceitar o PIN novo (e o dos administradores). Quem
-- ainda não criou PIN, e os perfis que só existem lá, entram como até aqui.
create or replace function public.verify_app_user(_username text, _password text)
returns text language plpgsql volatile security definer set search_path = public, extensions as $$
declare v_nome text; v_hash text; v picking_perfis;
begin
  select username, password_hash into v_nome, v_hash from app_users where lower(username) = lower(_username) limit 1;
  if v_nome is null then return null; end if;
  select * into v from picking_perfis where lower(parque) = lower(v_nome);
  if _password like 'sessao:%' then      -- vem do picking, já com sessão
    if v.utilizador is not null and exists (select 1 from picking_sessoes
         where token_hash = picking_hash(substr(_password, 8)) and utilizador = v.utilizador and expira_em > now()) then
      return v_nome;
    end if;
    return null;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('picking_login', 0));
  if picking_bloqueado('parque') then return null; end if;
  if v.utilizador is not null and picking_confere(v.utilizador, _password) is not null then return v_nome; end if;
  if v.pin_hash is null and v_hash = extensions.crypt(_password, v_hash) then return v_nome; end if;
  perform picking_falhou('parque');
  return null;
end $$;

revoke all on function public.verify_app_user(text, text) from public, anon, authenticated;
grant execute on function public.verify_app_user(text, text) to service_role;
revoke all on function public.picking_hash(text), public.picking_bloqueado(text), public.picking_falhou(text),
  public.picking_confere(text, text), public.picking_abrir_sessao(text, text, text, boolean), public.picking_pin_fraco(text),
  public.picking_sessao(), public.picking_exige_admin(), public.picking_entrar_parque(text)
  from public, anon, authenticated;
grant execute on function public.picking_entrar_parque(text) to authenticated;
grant execute on function public.picking_entrar(text, text, text), public.picking_criar_pin(text, text, text),
  public.picking_quem(), public.picking_sair(), public.picking_pins_estado(), public.picking_repor_pin(text),
  public.picking_definir_pin_consulta(text, text) to anon, authenticated;

notify pgrst, 'reload schema';
