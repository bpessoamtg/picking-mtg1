-- Desenhos na nuvem da app (2026-12-21)
-- A tarefa das 8h30/16h copia para o armazenamento "desenhos-obras":
--   * o PDF de processo de cada OF (pasta da obra, o da Qualidade/Logística)
--     das OVs das cargas e planos próximos e dos pendentes da serralharia;
--   * os desenhos de codificação dos modelos de coluna (lista do CPIS).
-- A app só lê; a lista é substituída inteira em cada sincronização.

create table if not exists desenhos_obras (
  id          bigserial primary key,
  tipo        text not null check (tipo in ('processo', 'modelo')),
  ov          text,
  "of"        text,
  codart      text,
  modelo      text,
  ordem       int  default 1,
  titulo      text,
  caminho     text not null,          -- chave no armazenamento
  origem      text,                   -- ficheiro na rede
  tamanho     bigint,
  modificado  timestamptz,
  copiado_em  timestamptz default now()
);
create index if not exists desenhos_obras_ov     on desenhos_obras (ov)     where tipo = 'processo';
create index if not exists desenhos_obras_codart on desenhos_obras (codart) where tipo = 'modelo';
create index if not exists desenhos_obras_modelo on desenhos_obras (modelo) where tipo = 'modelo';

alter table desenhos_obras enable row level security;
drop policy if exists "ler desenhos_obras" on desenhos_obras;
create policy "ler desenhos_obras" on desenhos_obras for select using (true);

-- Substitui a lista de um tipo. Recusa uma lista vazia quando já há mais de 10
-- (leitura falhada da rede não apaga tudo).
create or replace function importar_desenhos_obras(p_tipo text, p_linhas jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare n int; atuais int;
begin
  if p_tipo not in ('processo', 'modelo') then raise exception 'tipo inválido'; end if;
  n := coalesce(jsonb_array_length(p_linhas), 0);
  select count(*) into atuais from desenhos_obras where tipo = p_tipo;
  if n = 0 and atuais > 10 then raise exception 'lista vazia recusada (% atuais)', atuais; end if;
  delete from desenhos_obras where tipo = p_tipo;
  insert into desenhos_obras (tipo, ov, "of", codart, modelo, ordem, titulo, caminho, origem, tamanho, modificado)
  select p_tipo, l->>'ov', l->>'of', l->>'codart', l->>'modelo', coalesce((l->>'ordem')::int, 1),
         l->>'titulo', l->>'caminho', l->>'origem', (l->>'tamanho')::bigint, (l->>'modificado')::timestamptz
  from jsonb_array_elements(p_linhas) l;
  return n;
end $$;
grant execute on function importar_desenhos_obras(text, jsonb) to anon;

-- Armazenamento público só de PDFs (o maior processo medido tinha 5 MB)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('desenhos-obras', 'desenhos-obras', true, 31457280, array['application/pdf'])
on conflict (id) do update set public = true, file_size_limit = 31457280, allowed_mime_types = array['application/pdf'];

drop policy if exists "desenhos obras ler" on storage.objects;
create policy "desenhos obras ler" on storage.objects for select using (bucket_id = 'desenhos-obras');
drop policy if exists "desenhos obras carregar" on storage.objects;
create policy "desenhos obras carregar" on storage.objects for insert with check (bucket_id = 'desenhos-obras');
drop policy if exists "desenhos obras substituir" on storage.objects;
create policy "desenhos obras substituir" on storage.objects for update using (bucket_id = 'desenhos-obras') with check (bucket_id = 'desenhos-obras');
drop policy if exists "desenhos obras apagar" on storage.objects;
create policy "desenhos obras apagar" on storage.objects for delete using (bucket_id = 'desenhos-obras');
