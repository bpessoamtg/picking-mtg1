-- =====================================================
-- SERRALHARIA (2026-12-21)
-- Correr uma vez no SQL Editor do Supabase (projeto mtg1-picking).
--
-- Registo dos trabalhos dos serralheiros (retrabalho e alterações de colunas):
--   serr_pendentes  rejeições da linha de colunas (inTouch/CPIS), copiadas pelo PC às 8h30 e 16h
--   serr_catalogo   OV/OF/modelo para a pesquisa (CPIS + "Stock Modificado" do SAP), idem
--   serr_trabalhos  cada trabalho: início, pausas, fim, quantidade, tempo
--   serr_resolvidos rejeições dadas por resolvidas sem trabalho na app (admin)
--   serr_desenhos   PDFs carregados pelo Bruno/Pedro para os telemóveis
-- =====================================================

create table if not exists serr_pendentes (
  idrejeicao         text primary key,      -- 18 dígitos: em texto (o JavaScript não guarda números tão grandes)
  ov                 text,
  posnr              text,
  "of"               text,
  material           text,
  modelo             text,
  designacao         text,
  qtd                numeric not null default 0,   -- por fazer segundo o inTouch
  origem             text,
  motivo             text,
  obs                text,
  zona_amassadela    text,
  momento_amassadela text,
  rejeitado_em       timestamptz not null,
  data_ov            date,
  prioridade         smallint,
  extra              boolean,
  acabamento         text,
  importado_em       timestamptz not null default now()
);

create table if not exists serr_catalogo (
  id          bigserial primary key,
  ov          text,
  "of"        text,
  modelo      text,
  designacao  text,
  cliente     text,
  quantidade  numeric,
  utilizacao  text,
  data        date,
  versao      text                      -- cada importação grava com uma versão nova e só depois apaga a anterior
);
create index if not exists serr_catalogo_ov on serr_catalogo (ov);
create index if not exists serr_catalogo_of on serr_catalogo ("of");

create table if not exists serr_trabalhos (
  id                 bigserial primary key,
  operador           text not null,
  origem             text not null check (origem in ('Linha','Pintura','Stock','Expedição','Belux')),
  idrejeicao         text,
  ov                 text,
  "of"               text,
  modelo             text not null,
  designacao         text,
  trabalho           text not null,
  qtd_prevista       integer not null check (qtd_prevista > 0),
  quantidade         integer check (quantidade >= 0),     -- feitas, ao terminar
  zona_amassadela    text,
  momento_amassadela text,
  observacoes        text,
  obs_linha          text,
  data_entrada       date,
  inicio             timestamptz not null default now(),
  fim                timestamptz,
  pausa_desde        timestamptz,
  pausa_seg          integer not null default 0,
  pausas             integer not null default 0,
  tempo_seg          integer,
  estado             text not null default 'em_curso'
                       check (estado in ('em_curso','pausa','concluido','cancelado')),
  editado_por        text,
  excel_em           timestamptz,
  criado_em          timestamptz not null default now(),
  atualizado_em      timestamptz not null default now()
);
create index if not exists serr_trabalhos_rej on serr_trabalhos (idrejeicao);
create index if not exists serr_trabalhos_fim on serr_trabalhos (fim);
-- Cada serralheiro só tem um trabalho a contar tempo de cada vez (os outros ficam em pausa)
create unique index if not exists serr_um_em_curso on serr_trabalhos (operador) where estado = 'em_curso';

create table if not exists serr_resolvidos (
  idrejeicao  text primary key,
  quantidade  numeric,                 -- vazio = tudo
  motivo      text not null,
  por         text not null,
  em          timestamptz not null default now()
);

create table if not exists serr_desenhos (
  id            bigserial primary key,
  ov            text,
  modelo        text,
  titulo        text,
  caminho       text not null,
  tamanho       integer,
  carregado_por text,
  carregado_em  timestamptz not null default now()
);

-- Acesso pela app (mesmo modelo das outras tabelas da app de picking)
alter table serr_pendentes  enable row level security;
alter table serr_catalogo   enable row level security;
alter table serr_trabalhos  enable row level security;
alter table serr_resolvidos enable row level security;
alter table serr_desenhos   enable row level security;

drop policy if exists "ler serr_pendentes" on serr_pendentes;
create policy "ler serr_pendentes" on serr_pendentes for select using (true);
drop policy if exists "ler serr_catalogo" on serr_catalogo;
create policy "ler serr_catalogo" on serr_catalogo for select using (true);
drop policy if exists "tudo serr_trabalhos" on serr_trabalhos;
create policy "tudo serr_trabalhos" on serr_trabalhos for all using (true) with check (true);
drop policy if exists "tudo serr_resolvidos" on serr_resolvidos;
create policy "tudo serr_resolvidos" on serr_resolvidos for all using (true) with check (true);
drop policy if exists "tudo serr_desenhos" on serr_desenhos;
create policy "tudo serr_desenhos" on serr_desenhos for all using (true) with check (true);

grant select on serr_pendentes, serr_catalogo to anon;
grant select, insert, update on serr_trabalhos to anon;
grant select, insert, update, delete on serr_resolvidos, serr_desenhos to anon;
grant usage, select on sequence serr_trabalhos_id_seq, serr_desenhos_id_seq to anon;

-- Importação das rejeições da linha (substitui a lista inteira). Uma leitura
-- vazia com pendentes gravados é recusada (falha do lado do inTouch).
create or replace function public.importar_serr_pendentes(p_linhas jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_atual integer;
  v_novo  integer := jsonb_array_length(coalesce(p_linhas, '[]'::jsonb));
begin
  select count(*) into v_atual from serr_pendentes;
  if v_novo = 0 and v_atual > 10 then
    raise exception 'leitura vazia com % pendentes gravados: nada alterado', v_atual;
  end if;
  delete from serr_pendentes where true;
  insert into serr_pendentes (idrejeicao, ov, posnr, "of", material, modelo, designacao, qtd, origem,
                              motivo, obs, zona_amassadela, momento_amassadela, rejeitado_em,
                              data_ov, prioridade, extra, acabamento)
  select l->>'idrejeicao', l->>'ov', l->>'posnr', l->>'of', l->>'material', l->>'modelo',
         l->>'designacao', coalesce(nullif(l->>'qtd','')::numeric, 0), l->>'origem', l->>'motivo',
         l->>'obs', l->>'zona_amassadela', l->>'momento_amassadela', (l->>'rejeitado_em')::timestamptz,
         nullif(l->>'data_ov','')::date, nullif(l->>'prioridade','')::smallint,
         nullif(l->>'extra','')::boolean, l->>'acabamento'
    from jsonb_array_elements(p_linhas) l;
  return json_build_object('ok', true, 'antes', v_atual, 'agora', v_novo);
end; $$;
revoke all on function public.importar_serr_pendentes(jsonb) from public;
grant execute on function public.importar_serr_pendentes(jsonb) to anon;

-- Catálogo de pesquisa: o PC grava-o em lotes de 2000 com uma versão nova e no
-- fim ativa-a (apaga a anterior). Se a leitura nova for muito mais pequena do
-- que a gravada, ou se um lote falhar, a nova é deitada fora e fica a antiga.
create or replace function public.importar_serr_catalogo(p_versao text, p_linhas jsonb)
returns integer language plpgsql security definer set search_path = public as $$
begin
  insert into serr_catalogo (ov, "of", modelo, designacao, cliente, quantidade, utilizacao, data, versao)
  select l->>'ov', l->>'of', l->>'modelo', l->>'designacao', l->>'cliente',
         nullif(l->>'quantidade','')::numeric, nullif(l->>'utilizacao',''), nullif(l->>'data','')::date, p_versao
    from jsonb_array_elements(p_linhas) l;
  return jsonb_array_length(p_linhas);
end; $$;
revoke all on function public.importar_serr_catalogo(text, jsonb) from public;
grant execute on function public.importar_serr_catalogo(text, jsonb) to anon;

create or replace function public.ativar_serr_catalogo(p_versao text, p_descartar boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_novo  integer;
  v_atual integer;
begin
  select count(*) into v_novo  from serr_catalogo where versao = p_versao;
  select count(*) into v_atual from serr_catalogo where versao is distinct from p_versao;
  if p_descartar or v_novo < v_atual * 0.9 then
    delete from serr_catalogo where versao = p_versao;
    return json_build_object('ok', false, 'antes', v_atual, 'lidas', v_novo);
  end if;
  delete from serr_catalogo where versao is distinct from p_versao;
  return json_build_object('ok', true, 'antes', v_atual, 'agora', v_novo);
end; $$;
revoke all on function public.ativar_serr_catalogo(text, boolean) from public;
grant execute on function public.ativar_serr_catalogo(text, boolean) to anon;

-- Desenhos: pasta pública só para PDFs, até 20 MB cada
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('desenhos-serralharia', 'desenhos-serralharia', true, 20971520, array['application/pdf'])
on conflict (id) do nothing;

drop policy if exists "serr desenhos ler" on storage.objects;
create policy "serr desenhos ler" on storage.objects for select using (bucket_id = 'desenhos-serralharia');
drop policy if exists "serr desenhos carregar" on storage.objects;
create policy "serr desenhos carregar" on storage.objects for insert with check (bucket_id = 'desenhos-serralharia');
drop policy if exists "serr desenhos apagar" on storage.objects;
create policy "serr desenhos apagar" on storage.objects for delete using (bucket_id = 'desenhos-serralharia');

-- Para o botão "Importar serralheiro" do Expedição_Colunas (Tabela10).
-- Devolve os trabalhos terminados que ainda não passaram para o Excel, uma
-- linha por trabalho, colunas separadas por TAB (o texto livre perde TABs e
-- mudanças de linha). O Excel marca-os depois com serr_marcar_excel.
create or replace function public.serr_para_excel()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(string_agg(
           id::text || E'\t' ||
           coalesce(operador, '') || E'\t' ||
           coalesce(quantidade, 0)::text || E'\t' ||
           coalesce(ov, '') || E'\t' ||
           coalesce("of", '') || E'\t' ||
           regexp_replace(coalesce(modelo, ''), E'[\\t\\r\\n]+', ' ', 'g') || E'\t' ||
           coalesce(trabalho, '') || E'\t' ||
           coalesce(origem, '') || E'\t' ||
           coalesce(zona_amassadela, '') || E'\t' ||
           coalesce(momento_amassadela, '') || E'\t' ||
           regexp_replace(concat_ws('; ', nullif(btrim(observacoes), ''),
                                    case when nullif(btrim(obs_linha), '') is not null then 'Linha: ' || btrim(obs_linha) end),
                          E'[\\t\\r\\n]+', ' ', 'g') || E'\t' ||
           to_char(coalesce(data_entrada, (fim at time zone 'Europe/Lisbon')::date), 'YYYY-MM-DD') || E'\t' ||
           to_char((fim at time zone 'Europe/Lisbon')::date, 'YYYY-MM-DD') || E'\t' ||
           coalesce(tempo_seg, 0)::text,
           E'\n' order by fim, id), '')
    from serr_trabalhos
   where estado = 'concluido' and excel_em is null and coalesce(quantidade, 0) > 0;
$$;
revoke all on function public.serr_para_excel() from public;
grant execute on function public.serr_para_excel() to anon;

create or replace function public.serr_marcar_excel(p_ids bigint[])
returns integer language sql security definer set search_path = public as $$
  with m as (
    update serr_trabalhos set excel_em = now()
     where id = any(p_ids) and excel_em is null
    returning 1)
  select count(*)::integer from m;
$$;
revoke all on function public.serr_marcar_excel(bigint[]) from public;
grant execute on function public.serr_marcar_excel(bigint[]) to anon;
