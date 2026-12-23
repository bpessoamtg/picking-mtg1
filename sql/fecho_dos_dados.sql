-- Fecho dos dados (2026-12-23): só lê e grava quem entrou na app com o PIN, ou
-- uma rotina com chave própria. Correr uma vez no Supabase (SQL Editor); pode
-- repetir-se. FICA DESLIGADO: nada muda até correr o "LIGAR" lá em baixo.
--
-- Duas portas: picking_porta() corre antes de cada pedido à API (tabelas e
-- funções) e as regras de cada tabela usam a mesma conferência. Com o
-- interruptor desligado, só um pedido com o cabeçalho "x-porta-teste: 1" é
-- tratado como se estivesse fechado: serve para testar tudo antes.
--
-- LIGAR:
--   update picking_fecho set fechado = true, mudado_em = now();
--   update storage.buckets set public = false where id in ('desenhos-obras','desenhos-serralharia');
-- VOLTAR ATRÁS:
--   update picking_fecho set fechado = false, mudado_em = now();
--   update storage.buckets set public = true where id in ('desenhos-obras','desenhos-serralharia');
-- TIRAR A PORTA POR COMPLETO (se a API deixar de responder):
--   alter role authenticator reset pgrst.db_pre_request; notify pgrst, 'reload config';

create table if not exists picking_fecho (
  unico     boolean primary key default true check (unico),
  fechado   boolean not null default false,
  mudado_em timestamptz not null default now()
);
insert into picking_fecho default values on conflict do nothing;
create table if not exists picking_chaves (
  nome       text primary key,
  chave_hash text not null unique,        -- só o resumo; a chave está no PC de quem a usa
  papel      text not null check (papel in ('rotina','excel')),
  ativa      boolean not null default true,
  criado_em  timestamptz not null default now()
);
alter table picking_fecho  enable row level security;
alter table picking_chaves enable row level security;
revoke all on picking_fecho, picking_chaves from anon, authenticated;
insert into picking_chaves (nome, chave_hash, papel) values
  ('rotinas', '12346e7ed06e2cbc727f8b3c625f6b5495443801b0ac0459e179490960fc83d7', 'rotina'),
  ('pedro',   '310e32b62706a86d4897936d2a5ec34b8d144f30458aca3ae289ede7693b21d2', 'rotina'),
  ('excel',   '50fde65a48d00e957fce40360844d3ad58f90640a7a58894bda8917f5a25df16', 'excel')
on conflict (nome) do update set chave_hash = excluded.chave_hash, papel = excluded.papel;

create or replace function public.picking_cabecalho(p text) returns text
language sql stable set search_path = public as $$
  select coalesce(nullif(current_setting('request.headers', true), '')::json ->> p, '');
$$;
create or replace function public.picking_caminho() returns text
language sql stable set search_path = public as $$
  select regexp_replace(coalesce(current_setting('request.path', true), ''), '^/rest/v1', '');
$$;
-- Quem pede: o papel da sessão ou da chave; vazio se não for ninguém
create or replace function public.picking_papel() returns text
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select p.papel from picking_sessoes s join picking_perfis p on p.utilizador = s.utilizador
      where s.token_hash = picking_hash(nullif(picking_cabecalho('x-sessao'), '')) and s.expira_em > now()),
    (select c.papel from picking_chaves c
      where c.chave_hash = picking_hash(nullif(picking_cabecalho('x-chave'), '')) and c.ativa));
$$;
create or replace function public.picking_aberto() returns boolean
language sql stable security definer set search_path = public as $$
  select not coalesce((select fechado from picking_fecho), false) and picking_cabecalho('x-porta-teste') <> '1';
$$;
create or replace function public.picking_pode() returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v text;
begin
  if picking_aberto() then return true; end if;
  v := picking_papel();
  if v in ('admin', 'operador', 'serralheiro', 'rotina') then return true; end if;
  if v = 'consulta' then
    return coalesce(current_setting('request.method', true), '') in ('GET', 'HEAD') or picking_caminho() = '/uso_apps';
  end if;
  if v = 'excel' then return picking_caminho() in ('/rpc/serr_para_excel', '/rpc/serr_marcar_excel'); end if;
  return false;
end $$;
create or replace function public.picking_desenhos(p_gravar boolean) returns boolean
language sql stable security definer set search_path = public as $$
  select picking_aberto() or coalesce(picking_papel() in ('admin', 'operador', 'serralheiro', 'rotina')
                                      or (not p_gravar and picking_papel() = 'consulta'), false);
$$;
create or replace function public.picking_porta() returns void
language plpgsql stable security definer set search_path = public as $$
declare v_role text := coalesce(current_setting('role', true), ''); v_caminho text := picking_caminho();
begin
  if v_role not in ('anon', 'authenticated') or picking_aberto() then return; end if;
  -- O login, que confere ele próprio o que tem a conferir
  if v_caminho in ('/rpc/picking_entrar', '/rpc/picking_criar_pin', '/rpc/picking_quem', '/rpc/picking_sair',
                   '/rpc/picking_pins_estado', '/rpc/picking_repor_pin', '/rpc/picking_definir_pin_consulta') then return; end if;
  -- A app do parque tem o seu login: as tabelas dela têm regras próprias
  if v_role = 'authenticated' and coalesce(auth.jwt() -> 'app_metadata' ->> 'role', '') in ('admin', 'operator', 'inventory')
     and (v_caminho not like '/rpc/%' or v_caminho like '/rpc/parque\_%' or v_caminho like '/rpc/inventory\_%'
          or v_caminho = '/rpc/picking_entrar_parque') then return; end if;
  if picking_pode() then return; end if;
  if picking_papel() is null then
    raise sqlstate 'PT401' using message = 'sem_sessao', hint = 'Entre na app de picking com o seu PIN.';
  end if;
  raise sqlstate 'PT403' using message = 'sem_permissao', hint = 'Este perfil só consulta.';
end $$;
revoke all on function public.picking_cabecalho(text), public.picking_caminho(), public.picking_papel(), public.picking_aberto() from public, anon, authenticated;
revoke all on function public.picking_pode(), public.picking_desenhos(boolean), public.picking_porta() from public;
grant execute on function public.picking_pode(), public.picking_desenhos(boolean), public.picking_porta() to anon, authenticated, service_role;

-- Regras das tabelas: as que diziam "toda a gente" passam a conferir quem pede
do $$
declare p record; v text := '(select public.picking_pode())';
begin
  for p in select * from pg_policies
            where schemaname = 'public' and roles && array['anon', 'public']::name[] and (qual = 'true' or with_check = 'true') loop
    execute format('alter policy %I on public.%I', p.policyname, p.tablename)
      || case when p.qual = 'true' then ' using (' || v || ')' else '' end
      || case when p.with_check = 'true' then ' with check (' || v || ')' else '' end;
  end loop;
end $$;

-- Desenhos
drop policy if exists "desenhos obras ler"         on storage.objects;
drop policy if exists "desenhos obras carregar"    on storage.objects;
drop policy if exists "desenhos obras substituir"  on storage.objects;
drop policy if exists "desenhos obras apagar"      on storage.objects;
drop policy if exists "serr desenhos ler"          on storage.objects;
drop policy if exists "serr desenhos carregar"     on storage.objects;
drop policy if exists "serr desenhos apagar"       on storage.objects;
drop policy if exists "picking desenhos ler"       on storage.objects;
drop policy if exists "picking desenhos carregar"  on storage.objects;
drop policy if exists "picking desenhos substituir" on storage.objects;
drop policy if exists "picking desenhos apagar"    on storage.objects;
create policy "picking desenhos ler" on storage.objects for select
  using (bucket_id in ('desenhos-obras', 'desenhos-serralharia') and (select public.picking_desenhos(false)));
create policy "picking desenhos carregar" on storage.objects for insert
  with check (bucket_id in ('desenhos-obras', 'desenhos-serralharia') and (select public.picking_desenhos(true)));
create policy "picking desenhos substituir" on storage.objects for update
  using (bucket_id = 'desenhos-obras' and (select public.picking_desenhos(true)))
  with check (bucket_id = 'desenhos-obras' and (select public.picking_desenhos(true)));
create policy "picking desenhos apagar" on storage.objects for delete
  using (bucket_id in ('desenhos-obras', 'desenhos-serralharia') and (select public.picking_desenhos(true)));

-- A porta da API
do $$
declare v text;
begin
  select c into v from pg_roles r, unnest(r.rolconfig) c where r.rolname = 'authenticator' and c like 'pgrst.db_pre_request=%';
  if v is not null and v not like '%picking_porta' then raise exception 'Já existe outra porta na API: %', v; end if;
end $$;
alter role authenticator set pgrst.db_pre_request = 'public.picking_porta';
notify pgrst, 'reload config';
notify pgrst, 'reload schema';

-- Resumo: tabelas que ficaram com alguma regra aberta (deve dar zero linhas)
select tablename, policyname, roles::text from pg_policies
 where schemaname = 'public' and roles && array['anon', 'public']::name[] and (qual = 'true' or with_check = 'true')
union all
select relname, 'SEM REGRAS (RLS desligada)', '' from pg_class c
 where relnamespace = 'public'::regnamespace and relkind in ('r', 'p') and not relrowsecurity
   and has_table_privilege('anon', c.oid, 'select');
