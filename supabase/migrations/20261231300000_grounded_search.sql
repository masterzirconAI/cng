-- Search in passages of documents, by exact words and by meaning together, and answers that show their sources.
-- Passages are cut and searched on this server. Only the search by meaning, when a company asks for it, sends them to a provider.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

create extension if not exists unaccent with schema extensions;
-- French words whatever their ending and their accents.
create text search configuration documents.french_words (copy = pg_catalog.french);
alter text search configuration documents.french_words alter mapping for hword, hword_part, word with extensions.unaccent, pg_catalog.french_stem;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('search.passage_size', 'platform', 'Recherche dans les documents', 1, 'Taille d''un passage (caractères)', 'Plus court : plus précis. Plus long : plus de contexte. Un changement prépare à nouveau tous les documents.', 'integer', '1200', 300, 4000),
  ('search.passage_overlap', 'platform', 'Recherche dans les documents', 2, 'Texte répété entre deux passages (caractères)', 'Évite de perdre une phrase coupée. Un tiers du passage au maximum.', 'integer', '150', 0, 1000),
  ('search.min_words', 'platform', 'Recherche dans les documents', 3, 'Part des mots à retrouver (%)', 'En dessous, un passage n''est pas proposé. Les mots rares comptent plus que les mots courants.', 'integer', '30', 1, 100),
  ('search.per_document', 'platform', 'Recherche dans les documents', 4, 'Passages d''un même document au maximum', '', 'integer', '3', 1, 10),
  ('search.agent_passages', 'platform', 'Recherche dans les documents', 5, 'Passages donnés à un agent pour chaque recherche', 'Plus de passages : réponses plus complètes, mais plus chères.', 'integer', '8', 1, 20);

-- What some models expect before a text, and the closeness under which a passage has nothing to do with the question.
alter table ai.models add column query_prefix text not null default '' check (length(query_prefix) <= 500), add column document_prefix text not null default '' check (length(document_prefix) <= 500),
  add column min_closeness numeric(4,3) not null default 0 check (min_closeness between 0 and 1);
select pg_temp.patch('ai.save_model'::regproc, 'd.purpose := coalesce(d.purpose, ''chat'');', 'd.purpose := coalesce(d.purpose, ''chat''); d.query_prefix := coalesce(d.query_prefix, ''''); d.document_prefix := coalesce(d.document_prefix, ''''); d.min_closeness := coalesce(d.min_closeness, 0);',
  'daily_requests, purpose, is_active)', 'daily_requests, purpose, query_prefix, document_prefix, min_closeness, is_active)', 'd.daily_requests, d.purpose, d.is_active)', 'd.daily_requests, d.purpose, d.query_prefix, d.document_prefix, d.min_closeness, d.is_active)',
  'purpose = d.purpose,', 'purpose = d.purpose, query_prefix = d.query_prefix, document_prefix = d.document_prefix, min_closeness = d.min_closeness,');

-- Passages ------------------------------------------------------------------------------------------

-- Computed data only: the worker prepares it again.
drop trigger forget_meaning on documents.records;
drop function documents.forget_meaning(), documents.claim_meaning(), documents.finish_meaning(uuid, integer, jsonb), documents.search_meaning(uuid, uuid, uuid, text, boolean, integer), ai.meaning_model(uuid, uuid), private.meaning_model(uuid);
drop table documents.chunks, documents.meaning_index;

create table documents.passage_index (
  document_id uuid primary key references documents.records(id) on delete cascade,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  status text not null check (status in ('running', 'done', 'failed')),
  cutting text,                          -- how its passages were cut, null when there are none yet
  model_key text,                        -- the model of its vectors, null when it has none
  wanted text not null,                  -- what the last attempt was for: another wish starts the attempts again
  attempts integer not null default 1,
  next_at timestamptz not null default now(),
  error text
);
create index on documents.passage_index (tenant_id, model_key);
create table documents.passages (
  document_id uuid not null references documents.passage_index(document_id) on delete cascade,
  position integer not null,
  tenant_id uuid not null,
  page integer,
  heading text not null default '',
  body text not null,
  words tsvector not null,
  embedding extensions.vector,
  primary key (document_id, position)
);
create index on documents.passages (tenant_id);
create index on documents.passages using gin (words);

-- Questions whose right document is known, to measure the search instead of guessing. No document: nothing should be found.
create table documents.search_questions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  question text not null check (length(trim(question)) between 2 and 500),
  document_id uuid references documents.records(id) on delete cascade,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index on documents.search_questions (tenant_id);
create index on documents.search_questions (document_id);
create index on documents.search_questions (created_by);
alter table documents.passage_index enable row level security;
alter table documents.passages enable row level security;
alter table documents.search_questions enable row level security;
revoke all on documents.passage_index, documents.passages, documents.search_questions from public, anon, authenticated;

-- Answers: the passages they quote, and what could not be checked.
alter table ai.runs add column sources jsonb not null default '[]', add column doubts jsonb not null default '{}';

-- Another text or title: the passages no longer describe the document. A destroyed document also leaves the answers that quoted it.
create function documents.forget_passages() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from documents.passage_index where document_id = new.id;
  if new.current_version = 0 then
    update ai.runs r set sources = (select coalesce(jsonb_agg(case when s ->> 'document_id' = new.id::text then s - '{passage,heading}'::text[] else s end), '[]') from jsonb_array_elements(r.sources) s)
      where r.tenant_id = new.tenant_id and r.sources @> jsonb_build_array(jsonb_build_object('document_id', new.id));
  end if;
  return null;
end $$;
create trigger forget_passages after update of ocr_text, title on documents.records for each row
  when (old.ocr_text is distinct from new.ocr_text or old.title is distinct from new.title) execute function documents.forget_passages();

-- A company that switches the search by meaning off gets its vectors erased. The search by words goes on.
create or replace function private.erase_meaning() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(new.key, old.key) = 'ai.meaning_search' then
    update documents.passages p set embedding = null where embedding is not null and not private.setting_on(p.tenant_id, 'ai.meaning_search');
    update documents.passage_index i set model_key = null, attempts = attempts + 1 where not private.setting_on(i.tenant_id, 'ai.meaning_search') and (model_key is not null or status = 'running');
  end if;
  return null;
end $$;

-- The model of the search by meaning for a company, null when nobody asked for it. `usable`: the budget and the quota allow it now.
-- `key` changes with anything that changes the vectors.
create function private.meaning_model(p_tenant uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', id, 'model', model, 'provider', code, 'base_url', base_url, 'query_prefix', query_prefix, 'document_prefix', document_prefix, 'min_closeness', min_closeness,
      'key', md5(jsonb_build_array(id, provider_id, base_url, model, document_prefix)::text), 'confidential', allows_confidential and private.setting_on(p_tenant, 'ai.confidential'),
      'usable', (is_free or private.ai_budget_left(p_tenant) > 0) and (daily_requests is null or daily_requests > (select count(*) from ai.run_steps s where s.model_id = x.id and s.created_at >= date_trunc('day', now()))))
  from (select m.*, p.code, p.base_url, p.allows_confidential from ai.models m join ai.providers p on p.id = m.provider_id
    where m.purpose = 'embedding' and m.is_active and p.is_active and p.protocol = 'openai' order by m.priority, m.id limit 1) x
  where private.setting_on(null, 'ai.enabled') and private.setting_on(p_tenant, 'ai.tenant_enabled') and private.setting_on(p_tenant, 'ai.meaning_search') and private.tenant_has_feature(p_tenant, 'ai')
$$;

-- Null when this person cannot search by meaning now.
create function ai.meaning_model(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m jsonb;
begin
  perform private.require_member(p_tenant, p_actor);
  if private.ai_refusal(p_tenant, p_actor) is not null then return null; end if;
  m := private.meaning_model(p_tenant);
  return case when (m ->> 'usable')::boolean then m end;
end $$;

-- The next document to cut again, or whose vectors are missing. p_cutter: the version of the rules that cut.
create function documents.claim_passages(p_cutter text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare t record; m jsonb; d documents.records; i documents.passage_index; v_key text; v_wanted text;
  v_size integer := private.setting_number(null, 'search.passage_size'); v_overlap integer := private.setting_number(null, 'search.passage_overlap');
  v_cutting text := concat_ws('/', p_cutter, v_size, v_overlap);
begin
  for t in select id from platform.tenants where status in ('trial', 'active') loop
    m := private.meaning_model(t.id);
    select r.* into d from documents.records r left join documents.passage_index x on x.document_id = r.id
      cross join lateral (select case when (m ->> 'confidential')::boolean or not private.is_sensitive(r) then m ->> 'key' end as key) k
      where r.tenant_id = t.id and r.current_version > 0 and r.ocr_text is not null
        and (x.cutting is distinct from v_cutting or ((m ->> 'usable')::boolean and k.key is not null and x.model_key is distinct from k.key))
        and (x.document_id is null or (x.next_at <= now() and x.attempts < 5) or (x.status <> 'running' and x.wanted <> concat_ws(':', v_cutting, k.key)))
      order by r.updated_at desc limit 1 for update of r skip locked;
    continue when d.id is null;
    v_key := case when (m ->> 'confidential')::boolean or not private.is_sensitive(d) then m ->> 'key' end;
    v_wanted := concat_ws(':', v_cutting, v_key);
    insert into documents.passage_index as x (document_id, tenant_id, status, wanted, next_at) values (d.id, t.id, 'running', v_wanted, now() + interval '10 minutes')
      on conflict (document_id) do update set status = 'running', attempts = case when x.wanted = excluded.wanted then x.attempts + 1 else 1 end, wanted = excluded.wanted, next_at = excluded.next_at returning * into i;
    return jsonb_build_object('document_id', d.id, 'tenant_id', t.id, 'attempt', i.attempts, 'wanted', v_wanted, 'title', d.title, 'text', d.ocr_text, 'size', v_size, 'overlap', v_overlap, 'cutting', v_cutting,
      'model', case when v_key is not null and (m ->> 'usable')::boolean then m end);
  end loop;
  return null;
end $$;

-- p_passages: [{page, heading, body, embedding}], null when even the cutting failed. p_key: the model of the vectors, null when there are none.
create function documents.finish_passages(p_document uuid, p_attempt integer, p_wanted text, p_cutting text, p_key text, p_passages jsonb, p_error text) returns void language plpgsql security definer set search_path = '' as $$
declare i documents.passage_index; v_title text;
begin
  select title into v_title from documents.records where id = p_document for update;  -- same order as a change of the document
  select * into i from documents.passage_index where document_id = p_document and status = 'running' and attempts = p_attempt and wanted = p_wanted for update;
  if i.document_id is null then return; end if;  -- the document or the choice of the company changed meanwhile
  if p_passages is not null then
    delete from documents.passages where document_id = p_document;
    insert into documents.passages (document_id, position, tenant_id, page, heading, body, words, embedding)
      select p_document, n, i.tenant_id, (x ->> 'page')::integer, x ->> 'heading', x ->> 'body',
        setweight(to_tsvector('documents.french_words', v_title), 'A') || setweight(to_tsvector('documents.french_words', x ->> 'heading'), 'B') || to_tsvector('documents.french_words', x ->> 'body'), (x ->> 'embedding')::extensions.vector
      from jsonb_array_elements(p_passages) with ordinality c(x, n);
  end if;
  update documents.passage_index set status = case when p_error is null then 'done' else 'failed' end, error = left(p_error, 500), attempts = case when p_error is null then 0 else attempts end,
    cutting = case when p_passages is null then cutting else p_cutting end, model_key = case when p_passages is null then model_key else p_key end,
    next_at = now() + case when p_error is null then interval '0' else make_interval(mins => 5 * p_attempt) end where document_id = p_document;
end $$;

-- Words of a question that say nothing about its subject, beyond the short list that PostgreSQL already leaves out.
create function private.empty_words() returns text[] language sql stable set search_path = '' as $$
  select tsvector_to_array(to_tsvector('documents.french_words', 'le les est sont était être avoir a ont ce cet cette ces celui celle ceux celles cela ça ci dont où quel quelle quels quelles lequel laquelle quoi comment combien pourquoi quand
    est-ce si non oui plus moins très tout tous toute toutes comme donc or ni car chez entre sans sous vers aussi alors ainsi encore déjà doit doivent dois devoir peut peuvent peux faut faire fait font dit dire donne donner donne-moi
    trouve trouver cherche chercher montre montrer explique veux voudrais savoir sait connaître merci bonjour svp stp plaît il elle leur leurs aucun aucune chaque quelque quelques autre autres'))
$$;

-- The best passages this person can read: by words, by meaning, or by both when each gives its order (reciprocal rank fusion, where
-- words count for the share that was found).
-- Rights come first: a document the person cannot read never takes the place of another.
create function documents.search_passages(p_tenant uuid, p_actor uuid, p_query text, p_key text, p_embedding text, p_min_closeness numeric, p_sensitive boolean, p_document uuid, p_limit integer, p_per_document integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r record; v_doc documents.records; v_found jsonb := '[]'; v extensions.vector := p_embedding::extensions.vector; v_min_words numeric := private.setting_number(null, 'search.min_words') / 100;
begin
  perform private.require_member(p_tenant, p_actor);
  for r in
    with places as materialized (
      select x.entity_id, x.module_code, private.can_file(p_tenant, p_actor, x.entity_id, x.module_code, true) as manages, private.can_file(p_tenant, p_actor, x.entity_id, x.module_code, false) as reads
      from (select distinct entity_id, module_code from documents.records where tenant_id = p_tenant) x),
    docs as materialized (
      select d.id from documents.records d join places x on x.entity_id = d.entity_id and x.module_code = d.module_code
      where d.tenant_id = p_tenant and d.current_version > 0 and d.status <> 'archived' and not private.is_misread(d.id) and (p_document is null or d.id = p_document) and (p_sensitive or not private.is_sensitive(d))
        and (x.manages or (x.reads and (d.classification = 'internal' or d.uploaded_by = p_actor)) or exists (select 1 from documents.reader_grants g where g.document_id = d.id and g.user_id = p_actor))),
    asked as materialized (select lexeme, ('''' || replace(replace(lexeme, '\', '\\'), '''', '''''') || '''')::tsquery as word from unnest(to_tsvector('documents.french_words', coalesce(p_query, ''))) where lexeme <> all (private.empty_words())),
    hits as materialized (select p.document_id, p.position, a.lexeme, ts_rank(p.words, a.word) as rank from asked a join documents.passages p on p.words @@ a.word where p.tenant_id = p_tenant),
    weights as materialized (  -- a rare word says more than a common one, and one that no document holds says no more than the rarest
      select a.lexeme, ln(1 + (select count(*) from documents.passages where tenant_id = p_tenant) / (0.5 + greatest((select count(*) from hits h where h.lexeme = a.lexeme), 1))) as weight from asked a),
    by_words as (
      select h.document_id, h.position, sum(w.weight) / (select sum(weight) from weights) as share, sum(h.rank) as rank
      from hits h join weights w using (lexeme) join docs on docs.id = h.document_id group by 1, 2),
    words as (select document_id, position, share, row_number() over (order by share desc, rank desc, document_id, position) as n from by_words where share >= v_min_words order by n limit 60),
    by_meaning as (
      select p.document_id, p.position, 1 - (p.embedding operator(extensions.<=>) v) as closeness
      from docs join documents.passage_index i on i.document_id = docs.id and i.model_key = p_key join documents.passages p on p.document_id = docs.id
      where v is not null and extensions.vector_dims(p.embedding) = extensions.vector_dims(v)),
    meaning as (select document_id, position, closeness, row_number() over (order by closeness desc, document_id, position) as n from by_meaning where closeness >= p_min_closeness and closeness <= 1.001 order by n limit 60),
    both_ways as (select document_id, position, w.share, m.closeness, coalesce(w.share / (60 + w.n), 0) + coalesce(1.0 / (60 + m.n), 0) as score from words w full join meaning m using (document_id, position)),
    ranked as (select *, row_number() over (partition by document_id order by score desc, position) as n from both_ways)
    select k.*, p.page, p.heading, p.body from ranked k join documents.passages p using (document_id, position) where k.n <= p_per_document order by k.score desc, k.document_id, k.position limit p_limit
  loop
    select * into v_doc from documents.records where id = r.document_id;
    continue when not private.can_read_document(p_actor, v_doc);  -- the rule itself has the last word
    v_found := v_found || jsonb_build_object('id', v_doc.id, 'title', v_doc.title, 'file_name', v_doc.file_name, 'module', v_doc.module_code, 'classification', v_doc.classification, 'updated_at', v_doc.updated_at,
      'page', r.page, 'heading', r.heading, 'passage', r.body, 'closeness', round(r.closeness::numeric, 3), 'words', round(r.share::numeric, 2));
  end loop;
  return v_found;
end $$;

-- The whole text for an agent, which reads it in parts. `partial`: the reading stopped before the end of the file.
create or replace function ai.read_document(p_tenant uuid, p_actor uuid, p_id uuid, p_confidential boolean) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id);
begin
  if not p_confidential and private.is_sensitive(d) then raise exception 'Ce document est confidentiel : l''agent ne peut pas le lire.'; end if;
  if private.is_misread(p_id) then raise exception 'La lecture de ce document a été refusée par une personne : son texte n''est pas fiable.'; end if;
  return jsonb_build_object('id', d.id, 'title', d.title, 'text', coalesce(d.ocr_text, ''), 'partial', private.is_partial(d));
end $$;
-- A person refused what was read: nothing can rest on this text.
create function private.is_misread(p_document uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from documents.ocr_jobs where document_id = p_document and status <> 'skipped' and review_status = 'rejected')
$$;
create function private.is_partial(d documents.records) returns boolean language sql stable set search_path = '' as $$
  select coalesce(length(d.ocr_text) >= 200000 or exists (select 1 from documents.ocr_jobs j where j.document_id = d.id and j.status = 'done' and j.engine in ('text', 'tesseract', 'xml')
    and d.mime_type = 'application/pdf' and j.pages > 1 + length(d.ocr_text) - length(replace(d.ocr_text, E'\f', ''))), false)
$$;

-- Quality of the search, for the administrators of a company ------------------------------------------

create function documents.search_status(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m jsonb;
begin
  if not private.has_permission(p_tenant, p_actor, 'tenant.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  m := private.meaning_model(p_tenant);
  return (select jsonb_build_object(
      'documents', count(*), 'without_text', count(*) filter (where d.ocr_text is null), 'partial', count(*) filter (where private.is_partial(d)), 'refused', count(*) filter (where private.is_misread(d.id)),
      'ready', count(*) filter (where i.cutting is not null), 'waiting', count(*) filter (where d.ocr_text is not null and i.cutting is null),
      'meaning', m is not null, 'usable', coalesce((m ->> 'usable')::boolean, false),
      'model', (select name from ai.models where id = (m ->> 'id')::uuid), 'min_closeness', (m ->> 'min_closeness')::numeric,
      'with_meaning', count(*) filter (where i.model_key = m ->> 'key'),
      'kept_here', count(*) filter (where m is not null and d.ocr_text is not null and private.is_sensitive(d) and not (m ->> 'confidential')::boolean),
      'failed', count(*) filter (where i.status = 'failed'), 'error', max(i.error) filter (where i.status = 'failed'),
      'passages', (select count(*) from documents.passages where tenant_id = p_tenant),
      'questions', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'question', q.question, 'document_id', q.document_id, 'title', x.title) order by q.created_at, q.id), '[]')
        from documents.search_questions q left join documents.records x on x.id = q.document_id where q.tenant_id = p_tenant and (x.id is null or private.can_read_document(p_actor, x))))
    from documents.records d left join documents.passage_index i on i.document_id = d.id where d.tenant_id = p_tenant and d.current_version > 0);
end $$;

create function documents.retry_passages(p_tenant uuid, p_actor uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'tenant.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  update documents.passage_index set attempts = 0, next_at = now() where tenant_id = p_tenant and status = 'failed';
end $$;

create function documents.add_search_question(p_tenant uuid, p_actor uuid, p_question text, p_document uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'tenant.manage');
  if p_document is not null then perform private.readable_document(p_tenant, p_actor, p_document); end if;
  if (select count(*) from documents.search_questions where tenant_id = p_tenant) >= 50 then raise exception 'Cinquante questions au maximum.'; end if;
  insert into documents.search_questions (tenant_id, question, document_id, created_by) values (p_tenant, trim(p_question), p_document, p_actor) returning id into v_id;
  return v_id;
end $$;

create function documents.delete_search_question(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'tenant.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  delete from documents.search_questions where tenant_id = p_tenant and id = p_id;
  if not found then raise exception 'Question introuvable.' using errcode = 'P0002'; end if;
end $$;

create function documents.search_settings() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('size', private.setting_number(null, 'search.passage_size'), 'overlap', private.setting_number(null, 'search.passage_overlap'),
    'per_document', private.setting_number(null, 'search.per_document'), 'agent_passages', private.setting_number(null, 'search.agent_passages'))
$$;

-- Sources of an answer ------------------------------------------------------------------------------

create function ai.save_grounds(p_id uuid, p_sources jsonb, p_doubts jsonb) returns void language sql security definer set search_path = '' as $$
  update ai.runs set sources = p_sources, doubts = p_doubts where id = p_id and status = 'running'
$$;
-- The rights may have changed since the answer: a passage is shown only to someone who can still read its document.
create function private.run_sources(p_actor uuid, p_sources jsonb) returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(case when d.current_version > 0 and private.can_read_document(p_actor, d) then s || jsonb_build_object('title', d.title, 'readable', true)
    else jsonb_build_object('n', s -> 'n', 'readable', false) end order by (s ->> 'n')::integer), '[]')
  from jsonb_array_elements(p_sources) s left join documents.records d on d.id = (s ->> 'document_id')::uuid
$$;
select pg_temp.patch('ai.get_run'::regproc, '''model'', m.name,', '''sources'', private.run_sources(p_actor, r.sources), ''doubts'', r.doubts, ''model'', m.name,');
select pg_temp.patch('ai.erase_run'::regproc, 'answer = null', 'answer = null, sources = ''[]'', doubts = ''{}''');
select pg_temp.patch('ai.run_schedules'::regproc, 'answer = null', 'answer = null, sources = ''[]'', doubts = ''{}''');

update ai.agents set instructions = 'Cherche les passages utiles, lis le document quand un passage ne suffit pas, puis réponds à la question. Si rien ne correspond, dis-le.'
  where code = 'documents' and instructions = 'Cherche les documents utiles, lis-les, puis réponds en citant leur titre. Si rien ne correspond, dis-le.';

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where (p.pronamespace = 'ai'::regnamespace and p.proname in ('meaning_model', 'save_grounds', 'read_document'))
      or (p.pronamespace = 'documents'::regnamespace and p.proname in ('claim_passages', 'finish_passages', 'search_passages', 'search_status', 'retry_passages', 'add_search_question', 'delete_search_question', 'search_settings')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke all on function documents.forget_passages, private.meaning_model, private.is_partial, private.is_misread, private.empty_words, private.run_sources from public, anon, authenticated;
