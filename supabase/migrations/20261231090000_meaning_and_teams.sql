-- Search by meaning in the text of documents, and agents that consult other agents.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

create schema if not exists extensions;
create extension if not exists vector with schema extensions;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('ai.meaning_search', 'tenant', 'Agents IA', 10, 'Chercher les documents par le sens', 'Le texte de tous vos documents est envoyé au fournisseur du modèle de recherche. Les documents confidentiels, RH et paie suivent le réglage ci-dessus.', 'boolean', 'false', null, null);

alter table ai.models add column purpose text not null default 'chat' check (purpose in ('chat', 'embedding'));
alter table ai.run_steps alter column run_id drop not null, add column agent_id uuid references ai.agents(id), drop constraint run_steps_kind_check,
  add constraint run_steps_kind_check check (kind in ('model', 'tool', 'embedding')), add check (run_id is not null or kind = 'embedding');
create index idx_ai_steps_agent on ai.run_steps (agent_id);
alter table ai.agents add column helpers uuid[] not null default '{}';  -- the agents it can question

select pg_temp.patch('private.ai_models'::regproc, 'where m.is_active and', 'where m.purpose = ''chat'' and m.is_active and', 'or cardinality(a.tools) = 0)', 'or cardinality(a.tools || a.helpers::text[]) = 0)');
select pg_temp.patch('ai.save_model'::regproc, 'if d.is_free then', 'd.purpose := coalesce(d.purpose, ''chat''); if d.is_free then',
  'priority, daily_requests, is_active)', 'priority, daily_requests, purpose, is_active)', 'd.priority, d.daily_requests, d.is_active)', 'd.priority, d.daily_requests, d.purpose, d.is_active)',
  'daily_requests = d.daily_requests, is_active', 'daily_requests = d.daily_requests, purpose = d.purpose, is_active');
select pg_temp.patch('ai.model_to_check'::regproc, '''confidential'', false,', '''confidential'', false, ''purpose'', m.purpose,');
select pg_temp.patch('ai.save_agent'::regproc,
  'if d.model_id is not null and not exists (select 1 from ai.models where id = d.model_id)', 'd.helpers := coalesce(d.helpers, ''{}'');
  if v_id = any (d.helpers) then raise exception ''Un agent ne peut pas se consulter lui-même.''; end if;
  if exists (select 1 from unnest(d.helpers) h where not exists (select 1 from ai.agents where id = h)) then raise exception ''Agent introuvable.'' using errcode = ''P0002''; end if;
  if d.model_id is not null and not exists (select 1 from ai.models where id = d.model_id and purpose = ''chat'')',
  'instructions, tools, strategy,', 'instructions, tools, helpers, strategy,', 'd.instructions, d.tools, d.strategy,', 'd.instructions, d.tools, d.helpers, d.strategy,', 'tools = d.tools, strategy', 'tools = d.tools, helpers = d.helpers, strategy');

-- Agents that consult others: one level only, in the same request, with the same person's rights and limits.
create function private.ai_agent(a ai.agents) returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'purpose', a.purpose, 'instructions', a.instructions, 'tools', a.tools, 'max_steps', a.max_steps, 'max_output_tokens', a.max_output_tokens)
$$;
select pg_temp.patch('ai.claim_run'::regproc,
  '''agent'', jsonb_build_object(''name'', a.name, ''purpose'', a.purpose, ''instructions'', a.instructions, ''tools'', a.tools, ''max_steps'', a.max_steps, ''max_output_tokens'', a.max_output_tokens))',
  '''agent'', private.ai_agent(a), ''helpers'', (select coalesce(jsonb_agg(private.ai_agent(h) || jsonb_build_object(''models'', private.ai_models(r.tenant_id, h)) order by h.name), ''[]'') from ai.agents h where h.id = any (a.helpers) and h.is_active))');

drop function ai.check_run(uuid, uuid);
create function ai.check_run(p_id uuid, p_model uuid, p_agent uuid default null) returns text language plpgsql stable security definer set search_path = '' as $$
declare r ai.runs; a ai.agents;
begin
  select * into r from ai.runs where id = p_id;
  if r.status <> 'running' then return 'cancelled'; end if;
  select * into a from ai.agents where id = coalesce(p_agent, r.agent_id);
  return coalesce(private.ai_refusal(r.tenant_id, r.user_id), case when not exists (select 1 from jsonb_array_elements(private.ai_models(r.tenant_id, a)) m where m ->> 'id' = p_model::text)
    then 'Le budget ou le quota de ce modèle est atteint.' end);
end $$;
drop function ai.record_step(uuid, text, text, uuid, int, int, int, boolean);
create function ai.record_step(p_id uuid, p_kind text, p_name text, p_model uuid, p_input int, p_output int, p_ms int, p_ok boolean, p_agent uuid default null) returns void language sql security definer set search_path = '' as $$
  insert into ai.run_steps (tenant_id, run_id, agent_id, kind, name, model_id, input_tokens, output_tokens, cost, duration_ms, ok)
  select r.tenant_id, r.id, p_agent, p_kind, p_name, p_model, p_input, p_output, coalesce((select (p_input * m.input_price + p_output * m.output_price) / 1000000 from ai.models m where m.id = p_model), 0), p_ms, p_ok
  from ai.runs r where r.id = p_id
$$;
select pg_temp.patch('ai.get_run'::regproc, '''kind'', s.kind,', '''kind'', s.kind, ''agent'', (select name from ai.agents where id = s.agent_id),');

insert into ai.agents (code, name, purpose, instructions, tools, helpers) values
  ('direction', 'Assistant de direction', 'Répond aux questions qui touchent plusieurs domaines, en consultant les autres agents.',
   'Demande à chaque agent utile ce qui relève de lui, avec une question précise et complète. Compare leurs réponses, signale ce qui se contredit, puis réponds en disant d''où vient chaque information.',
   '{my_notifications}', (select array_agg(id) from ai.agents where code in ('documents', 'finance', 'projects')));

-- Search by meaning -------------------------------------------------------------------------------

create table documents.meaning_index (
  document_id uuid primary key references documents.records(id) on delete cascade,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  model_id uuid not null references ai.models(id) on delete cascade,
  status text not null check (status in ('running', 'done', 'failed')),
  attempts integer not null default 1,
  next_at timestamptz not null default now()
);
create index on documents.meaning_index (tenant_id, model_id);
create index on documents.meaning_index (model_id);
create table documents.chunks (
  document_id uuid not null references documents.meaning_index(document_id) on delete cascade,
  position integer not null,
  body text not null,
  embedding extensions.vector not null,
  primary key (document_id, position)
);
alter table documents.meaning_index enable row level security;
alter table documents.chunks enable row level security;
revoke all on documents.meaning_index, documents.chunks from public, anon, authenticated;

-- Another text: what was computed no longer describes the document.
create function documents.forget_meaning() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from documents.meaning_index where document_id = new.id;
  return new;
end $$;
create trigger forget_meaning after update of ocr_text on documents.records for each row when (old.ocr_text is distinct from new.ocr_text) execute function documents.forget_meaning();
-- A company that switches it off gets its data erased.
create function private.erase_meaning() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(new.key, old.key) = 'ai.meaning_search' then
    delete from documents.meaning_index i where not private.setting_on(i.tenant_id, 'ai.meaning_search');
  end if;
  return null;
end $$;
create trigger erase_meaning after insert or update or delete on core.setting_values for each row execute function private.erase_meaning();

-- The model that computes meaning for a company. The same one must serve the documents and the questions.
create function private.meaning_model(p_tenant uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select case when (is_free or private.ai_budget_left(p_tenant) > 0) and (daily_requests is null or daily_requests > (select count(*) from ai.run_steps s where s.model_id = x.id and s.created_at >= date_trunc('day', now())))
    then jsonb_build_object('id', id, 'model', model, 'provider', code, 'base_url', base_url, 'context_tokens', context_tokens, 'confidential', allows_confidential and private.setting_on(p_tenant, 'ai.confidential')) end
  from (select m.*, p.code, p.base_url, p.allows_confidential from ai.models m join ai.providers p on p.id = m.provider_id
    where m.purpose = 'embedding' and m.is_active and p.is_active and p.protocol = 'openai' order by m.priority, m.id limit 1) x
$$;

-- Null when this person cannot search by meaning.
create function ai.meaning_model(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  if private.ai_refusal(p_tenant, p_actor) is not null or not private.setting_on(p_tenant, 'ai.meaning_search') then return null; end if;
  return private.meaning_model(p_tenant);
end $$;

create function private.is_sensitive(d documents.records) returns boolean language sql immutable set search_path = '' as $$ select d.classification = 'confidential' or d.module_code in ('HR', 'PAYROLL') $$;

create function documents.claim_meaning() returns jsonb language plpgsql security definer set search_path = '' as $$
declare t record; m jsonb; d documents.records; i documents.meaning_index;
begin
  if not private.setting_on(null, 'ai.enabled') then return null; end if;
  for t in select id from platform.tenants where status in ('trial', 'active') and private.setting_on(id, 'ai.meaning_search') and private.setting_on(id, 'ai.tenant_enabled') and private.tenant_has_feature(id, 'ai') loop
    m := private.meaning_model(t.id);
    continue when m is null;
    delete from documents.meaning_index where tenant_id = t.id and model_id <> (m ->> 'id')::uuid;
    select r.* into d from documents.records r left join documents.meaning_index x on x.document_id = r.id
      where r.tenant_id = t.id and r.current_version > 0 and r.ocr_text is not null and ((m ->> 'confidential')::boolean or not private.is_sensitive(r))
        and (x.document_id is null or (x.status <> 'done' and x.attempts < 5 and x.next_at <= now())) order by r.updated_at desc limit 1 for update of r skip locked;
    continue when d.id is null;
    insert into documents.meaning_index (document_id, tenant_id, model_id, status, next_at) values (d.id, t.id, (m ->> 'id')::uuid, 'running', now() + interval '10 minutes')
      on conflict (document_id) do update set status = 'running', attempts = documents.meaning_index.attempts + 1, next_at = now() + interval '10 minutes' returning * into i;
    return jsonb_build_object('document_id', d.id, 'tenant_id', t.id, 'attempt', i.attempts, 'title', d.title, 'text', d.ocr_text, 'model', m);
  end loop;
  return null;
end $$;

-- p_chunks: [{body, embedding}]. Null: it failed, and is tried again later.
create function documents.finish_meaning(p_document uuid, p_attempt integer, p_chunks jsonb) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from documents.meaning_index where document_id = p_document and status = 'running' and attempts = p_attempt for update;
  if not found then return; end if;  -- the text changed meanwhile
  if p_chunks is not null then
    delete from documents.chunks where document_id = p_document;
    insert into documents.chunks select p_document, n, x ->> 'body', (x ->> 'embedding')::extensions.vector from jsonb_array_elements(p_chunks) with ordinality c(x, n);
  end if;
  update documents.meaning_index set status = case when p_chunks is null then 'failed' else 'done' end, next_at = now() + make_interval(mins => 5 * p_attempt) where document_id = p_document;
end $$;

create function ai.record_embedding(p_tenant uuid, p_model uuid, p_tokens int, p_ms int, p_ok boolean) returns void language sql security definer set search_path = '' as $$
  insert into ai.run_steps (tenant_id, kind, name, model_id, input_tokens, cost, duration_ms, ok) select p_tenant, 'embedding', model, id, p_tokens, p_tokens * input_price / 1000000, p_ms, p_ok from ai.models where id = p_model
$$;

-- The closest passages first, one per document, among what this person can read.
create function documents.search_meaning(p_tenant uuid, p_actor uuid, p_model uuid, p_embedding text, p_sensitive boolean, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare x record; d documents.records; v_found jsonb := '[]'; v extensions.vector := p_embedding::extensions.vector;
begin
  perform private.require_member(p_tenant, p_actor);
  for x in select document_id, body, distance from (select distinct on (c.document_id) c.document_id, c.body, c.embedding operator(extensions.<=>) v as distance
      from documents.chunks c join documents.meaning_index i on i.document_id = c.document_id
      where i.tenant_id = p_tenant and i.model_id = p_model and i.status = 'done' and extensions.vector_dims(c.embedding) = extensions.vector_dims(v)
      order by c.document_id, c.embedding operator(extensions.<=>) v) best order by distance limit 2000 loop
    select * into d from documents.records where id = x.document_id and current_version > 0 and status <> 'archived';
    continue when d.id is null or (not p_sensitive and private.is_sensitive(d)) or not private.can_read_document(p_actor, d);
    v_found := v_found || jsonb_build_object('id', d.id, 'title', d.title, 'file_name', d.file_name, 'module', d.module_code, 'classification', d.classification, 'updated_at', d.updated_at,
      'passage', x.body, 'closeness', round((1 - x.distance)::numeric, 3));
    exit when jsonb_array_length(v_found) >= p_limit;
  end loop;
  return v_found;
end $$;

-- French words are found whatever their ending, with or without artificial intelligence.
create index idx_documents_french on documents.records using gin (to_tsvector('french', coalesce(ocr_text, '')));
select pg_temp.patch('documents.list'::regproc, 'plainto_tsquery(''simple'', p_search))', 'plainto_tsquery(''simple'', p_search)
        or to_tsvector(''french'', coalesce(d.ocr_text, '''')) @@ plainto_tsquery(''french'', p_search))');

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where (p.pronamespace = 'ai'::regnamespace and p.proname in ('check_run', 'record_step', 'meaning_model', 'record_embedding'))
      or (p.pronamespace = 'documents'::regnamespace and p.proname in ('claim_meaning', 'finish_meaning', 'search_meaning')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke all on function private.ai_agent, private.meaning_model, private.is_sensitive, private.erase_meaning, documents.forget_meaning from public, anon, authenticated;
