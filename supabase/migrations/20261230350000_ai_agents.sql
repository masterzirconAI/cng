-- AI agents. The Pilot registers providers, models and agents; companies decide whether to use them.
--
-- Everything is off by default, and paid models need both a permission and a budget. The key of a provider is
-- never here: the server holds it. An agent acts with the rights of the person who asks, and only through
-- the tools it was given. What it wants to write waits for that person's approval.

-- The first tables were a draft that nothing uses. They go only if they are empty.
do $$ declare t text; v_used boolean; begin
  foreach t in array array['runs', 'agents', 'agent_tools', 'agent_tool_permissions', 'prompt_templates', 'approval_requests', 'usage_records', 'budgets', 'security_events'] loop
    execute format('select exists (select 1 from ai.%I)', t) into v_used;
    if v_used then raise exception 'ai.% contains data: nothing was changed', t; end if;
  end loop;
end $$;
drop table ai.usage_records, ai.approval_requests, ai.agent_tool_permissions, ai.agent_tools, ai.prompt_templates, ai.budgets, ai.security_events, ai.runs, ai.agents;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('ai.enabled', 'platform', 'Agents IA', 1, 'Activer les agents IA', 'Coupe ou autorise tous les agents. Chaque entreprise doit aussi les activer.', 'boolean', 'false', null, null),
  ('ai.paid_allowed', 'platform', 'Agents IA', 2, 'Autoriser les modèles payants', 'Sinon, seuls les modèles gratuits répondent.', 'boolean', 'false', null, null),
  ('ai.monthly_budget', 'platform', 'Agents IA', 3, 'Budget mensuel de CNG (€)', 'Atteint, les modèles payants s''arrêtent jusqu''au mois suivant.', 'amount', '0', 0, 1000000),
  ('ai.tenant_max_budget', 'platform', 'Agents IA', 4, 'Budget mensuel maximal d''une entreprise (€)', '', 'amount', '0', 0, 1000000),
  ('ai.daily_runs', 'platform', 'Agents IA', 5, 'Demandes par personne et par jour', '', 'integer', '50', 1, 10000),
  ('ai.tenant_enabled', 'tenant', 'Agents IA', 6, 'Utiliser les agents IA dans l''entreprise', 'Vos questions et les données utiles à la réponse sont envoyées au fournisseur du modèle choisi par CNG.', 'boolean', 'false', null, null),
  ('ai.tenant_budget', 'tenant', 'Agents IA', 7, 'Budget mensuel de l''entreprise (€)', 'Pour les modèles payants, dans la limite fixée par CNG.', 'amount', '0', 0, 1000000),
  ('ai.confidential', 'tenant', 'Agents IA', 8, 'Autoriser les données confidentielles', 'Documents confidentiels, ressources humaines et paie, seulement avec un fournisseur que CNG a approuvé pour cela.', 'boolean', 'false', null, null),
  ('ai.retention_days', 'tenant', 'Agents IA', 9, 'Conserver les échanges (jours)', 'Ensuite, les textes sont effacés. Les coûts restent.', 'integer', '30', 1, 365);

-- A licence belongs to a module.
alter table licensing.addons add column feature text;
update licensing.addons set feature = 'documents' where code = 'document_collaboration';
alter table licensing.addons alter column feature set not null;
insert into licensing.addons (code, name, description, feature) values ('ai_agents', 'Agents IA', 'Poser des questions aux agents IA et approuver leurs propositions.', 'ai');
create or replace function private.has_addon(p_tenant uuid, p_user uuid, p_code text) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_active_member(p_tenant, p_user) and exists (select 1 from licensing.addon_members m join licensing.addons a on a.code = m.addon_code
    where m.tenant_id = p_tenant and m.addon_code = p_code and m.user_id = p_user and private.tenant_has_feature(p_tenant, a.feature))
$$;

create table ai.providers (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[a-z][a-z0-9_]{1,29}$'),  -- also the name of its key on the server
  name text not null,
  protocol text not null check (protocol in ('anthropic', 'openai')),
  base_url text not null default '',
  allows_confidential boolean not null default false,
  is_active boolean not null default false
);
create table ai.models (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid not null references ai.providers(id),
  model text not null,
  name text not null,
  is_free boolean not null,
  input_price numeric(12,4) not null default 0 check (input_price >= 0),    -- euros for a million tokens
  output_price numeric(12,4) not null default 0 check (output_price >= 0),
  context_tokens integer not null check (context_tokens between 1000 and 10000000),
  supports_tools boolean not null,
  quality smallint not null check (quality between 1 and 3),
  priority smallint not null default 100,
  daily_requests integer check (daily_requests > 0),                         -- quota of the free tier
  is_active boolean not null default false,
  checked_at timestamptz, check_ok boolean, check_ms integer, check_message text,
  unique (provider_id, model),
  check (is_free or input_price > 0 or output_price > 0)                      -- a paid model has a known price
);
create table ai.agents (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[a-z][a-z0-9_]{1,29}$'),
  name text not null,
  purpose text not null,
  instructions text not null,
  tools text[] not null default '{}',
  strategy text not null default 'free_first' check (strategy in ('free_first', 'cheapest', 'quality')),
  min_quality smallint not null default 1 check (min_quality between 1 and 3),
  model_id uuid references ai.models(id),                                    -- always this one, if set
  max_steps smallint not null default 8 check (max_steps between 1 and 30),
  max_output_tokens integer not null default 8000 check (max_output_tokens between 500 and 64000),
  is_active boolean not null default false,
  version integer not null default 1
);
create index idx_ai_agents_model on ai.agents (model_id);

create table ai.schedules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  agent_id uuid not null references ai.agents(id),
  question text not null,
  frequency text not null check (frequency in ('daily', 'weekly', 'monthly')),
  hour smallint not null check (hour between 0 and 23),
  next_run_at timestamptz not null,
  is_active boolean not null default true
);
create index idx_ai_schedules_next on ai.schedules (next_run_at) where is_active;
create index idx_ai_schedules_user on ai.schedules (tenant_id, user_id);
create index idx_ai_schedules_account on ai.schedules (user_id);
create index idx_ai_schedules_agent on ai.schedules (agent_id);

create table ai.runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  user_id uuid references auth.users(id) on delete set null,
  agent_id uuid not null references ai.agents(id),
  agent_version integer not null,
  previous_id uuid references ai.runs(id) on delete set null,                -- the exchange it continues
  schedule_id uuid references ai.schedules(id) on delete set null,
  status text not null default 'queued' check (status in ('queued', 'running', 'done', 'failed', 'cancelled')),
  question text,                                                             -- erased with the answer after the retention time
  answer text,
  error text,
  model_id uuid references ai.models(id),
  confidential boolean not null default false,                               -- may repeat confidential data: only an approved provider can continue it
  created_at timestamptz not null default now(),
  started_at timestamptz,
  finished_at timestamptz
);
create index idx_ai_runs_user on ai.runs (tenant_id, user_id, created_at desc);
create index idx_ai_runs_waiting on ai.runs (created_at) where status in ('queued', 'running');
create index idx_ai_runs_account on ai.runs (user_id);
create index idx_ai_runs_agent on ai.runs (agent_id);
create index idx_ai_runs_previous on ai.runs (previous_id);
create index idx_ai_runs_schedule on ai.runs (schedule_id);
create index idx_ai_runs_model on ai.runs (model_id);

-- What was called, how long it took and what it cost. Never the content.
create table ai.run_steps (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  run_id uuid not null references ai.runs(id) on delete cascade,
  kind text not null check (kind in ('model', 'tool')),
  name text not null,
  model_id uuid references ai.models(id),
  input_tokens integer not null default 0,
  output_tokens integer not null default 0,
  cost numeric(14,6) not null default 0,
  duration_ms integer not null,
  ok boolean not null,
  created_at timestamptz not null default now()
);
create index idx_ai_steps_run on ai.run_steps (run_id);
create index idx_ai_steps_tenant on ai.run_steps (tenant_id, created_at);
create index idx_ai_steps_model on ai.run_steps (model_id, created_at);
create index idx_ai_steps_date on ai.run_steps (created_at);

create table ai.proposals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  run_id uuid not null references ai.runs(id) on delete cascade,
  tool text not null,
  summary text not null,
  input jsonb not null,
  status text not null default 'pending' check (status in ('pending', 'running', 'done', 'refused', 'failed')),
  message text,
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create index idx_ai_proposals_run on ai.proposals (run_id);
create index idx_ai_proposals_tenant on ai.proposals (tenant_id);

-- Rights and budgets ---------------------------------------------------------------------------

-- Null when this person can use the agents, otherwise why not.
create function private.ai_refusal(p_tenant uuid, p_user uuid) returns text language sql stable security definer set search_path = '' as $$
  select case when not private.setting_on(null, 'ai.enabled') then 'Les agents IA sont désactivés par CNG.'
    when not private.tenant_has_feature(p_tenant, 'ai') then 'L''offre de votre entreprise ne comprend pas les agents IA.'
    when not private.setting_on(p_tenant, 'ai.tenant_enabled') then 'Votre entreprise n''a pas activé les agents IA.'
    when not private.has_addon(p_tenant, p_user, 'ai_agents') then 'Il faut la licence « Agents IA ». Demandez-la à votre administrateur.' end
$$;

create function private.ai_month() returns timestamptz language sql stable set search_path = '' as $$
  select date_trunc('month', now() at time zone 'Europe/Paris') at time zone 'Europe/Paris'
$$;

-- What a company can still spend this month, within its own limit, the one of the Pilot and the budget of CNG.
create function private.ai_budget_left(p_tenant uuid) returns numeric language sql stable security definer set search_path = '' as $$
  select case when not private.setting_on(null, 'ai.paid_allowed') then 0 else greatest(0, least(
    least(private.setting_number(p_tenant, 'ai.tenant_budget'), private.setting_number(null, 'ai.tenant_max_budget'))
      - (select coalesce(sum(cost), 0) from ai.run_steps where tenant_id = p_tenant and created_at >= private.ai_month()),
    private.setting_number(null, 'ai.monthly_budget') - (select coalesce(sum(cost), 0) from ai.run_steps where created_at >= private.ai_month()))) end
$$;

-- The router: the models an agent can use now, best first. A paid model needs enough budget for its longest answer.
create function private.ai_models(p_tenant uuid, a ai.agents) returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'model', m.model, 'provider', p.code, 'protocol', p.protocol, 'base_url', p.base_url, 'context_tokens', m.context_tokens,
      'confidential', p.allows_confidential and private.setting_on(p_tenant, 'ai.confidential'))
    order by (m.check_ok is false and m.checked_at > now() - interval '15 minutes'),  -- one that just failed goes last
      case when a.strategy = 'free_first' and not m.is_free then 1 else 0 end, case when a.strategy = 'quality' then -m.quality end,
      case when a.strategy <> 'free_first' then m.input_price + m.output_price end, m.priority, m.input_price + m.output_price, m.id), '[]')
  from ai.models m join ai.providers p on p.id = m.provider_id
  where m.is_active and p.is_active and m.quality >= a.min_quality and (a.model_id is null or a.model_id = m.id) and (m.supports_tools or cardinality(a.tools) = 0)
    and (m.is_free or private.ai_budget_left(p_tenant) >= (a.max_output_tokens * m.output_price + 4000 * m.input_price) / 1000000)
    and (m.daily_requests is null or m.daily_requests > (select count(*) from ai.run_steps s where s.model_id = m.id and s.created_at >= date_trunc('day', now())))
$$;

-- The Pilot ------------------------------------------------------------------------------------

create function private.require_operator(p_actor uuid) returns void language plpgsql stable set search_path = '' as $$
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
end $$;

create function ai.registry(p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_operator(p_actor);
  return jsonb_build_object('enabled', private.setting_on(null, 'ai.enabled'), 'paid_allowed', private.setting_on(null, 'ai.paid_allowed'), 'budget', private.setting_number(null, 'ai.monthly_budget'),
    'spent', (select coalesce(sum(cost), 0) from ai.run_steps where created_at >= private.ai_month()),
    'providers', (select coalesce(jsonb_agg(to_jsonb(p) order by p.name), '[]') from ai.providers p),
    'models', (select coalesce(jsonb_agg(to_jsonb(m) || jsonb_build_object('requests_today', (select count(*) from ai.run_steps s where s.model_id = m.id and s.created_at >= date_trunc('day', now())))
      order by m.name), '[]') from ai.models m),
    'agents', (select coalesce(jsonb_agg(to_jsonb(a) order by a.name), '[]') from ai.agents a),
    'tenants', (select coalesce(jsonb_agg(to_jsonb(x) order by x.cost desc, x.runs desc), '[]') from (select t.legal_name as name, count(distinct s.run_id) as runs,
        sum(s.input_tokens) as input_tokens, sum(s.output_tokens) as output_tokens, sum(s.cost) as cost
      from ai.run_steps s join platform.tenants t on t.id = s.tenant_id where s.created_at >= private.ai_month() group by t.id) x),
    'runs', (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]') from (select r.id, t.legal_name as tenant, a.name as agent, r.status, r.error, r.created_at, m.name as model,
        r.schedule_id is not null as scheduled, extract(epoch from r.finished_at - r.started_at)::int as seconds, (select coalesce(sum(cost), 0) from ai.run_steps where run_id = r.id) as cost
      from ai.runs r join platform.tenants t on t.id = r.tenant_id join ai.agents a on a.id = r.agent_id left join ai.models m on m.id = r.model_id order by r.created_at desc limit 50) x));
end $$;

create function private.log_ai(p_actor uuid, p_action text, p_type text, p_id uuid, p_metadata jsonb) returns void language sql security definer set search_path = '' as $$
  insert into audit.events (actor_user_id, action, resource_type, resource_id, metadata) values (p_actor, p_action, p_type, p_id::text, p_metadata)
$$;

create function ai.save_provider(p_actor uuid, p_id uuid, p_data jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := coalesce(p_id, gen_random_uuid()); d ai.providers := jsonb_populate_record(null::ai.providers, p_data);
begin
  perform private.require_operator(p_actor);
  if exists (select 1 from ai.providers where code = d.code and id <> v_id) then raise exception 'Ce code est déjà utilisé.'; end if;
  if p_id is not null and not exists (select 1 from ai.providers where id = p_id) then raise exception 'Fournisseur introuvable.' using errcode = 'P0002'; end if;
  insert into ai.providers values (v_id, d.code, d.name, d.protocol, d.base_url, d.allows_confidential, d.is_active)
  on conflict (id) do update set code = d.code, name = d.name, protocol = d.protocol, base_url = d.base_url, allows_confidential = d.allows_confidential, is_active = d.is_active;
  perform private.log_ai(p_actor, 'ai_provider.saved', 'ai_provider', v_id, p_data);
  return v_id;
end $$;

create function ai.save_model(p_actor uuid, p_id uuid, p_data jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := coalesce(p_id, gen_random_uuid()); d ai.models := jsonb_populate_record(null::ai.models, p_data);
begin
  perform private.require_operator(p_actor);
  if not exists (select 1 from ai.providers where id = d.provider_id) then raise exception 'Fournisseur introuvable.' using errcode = 'P0002'; end if;
  if exists (select 1 from ai.models where provider_id = d.provider_id and model = d.model and id <> v_id) then raise exception 'Ce modèle est déjà enregistré.'; end if;
  if not d.is_free and d.input_price + d.output_price = 0 then raise exception 'Indiquez le prix de ce modèle payant.'; end if;
  if d.is_free then d.input_price := 0; d.output_price := 0; end if;
  if p_id is null then
    insert into ai.models (id, provider_id, model, name, is_free, input_price, output_price, context_tokens, supports_tools, quality, priority, daily_requests, is_active)
    values (v_id, d.provider_id, d.model, d.name, d.is_free, d.input_price, d.output_price, d.context_tokens, d.supports_tools, d.quality, d.priority, d.daily_requests, d.is_active);
  else
    update ai.models set provider_id = d.provider_id, model = d.model, name = d.name, is_free = d.is_free, input_price = d.input_price, output_price = d.output_price,
      context_tokens = d.context_tokens, supports_tools = d.supports_tools, quality = d.quality, priority = d.priority, daily_requests = d.daily_requests, is_active = d.is_active where id = p_id;
    if not found then raise exception 'Modèle introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log_ai(p_actor, 'ai_model.saved', 'ai_model', v_id, p_data);
  return v_id;
end $$;

create function ai.save_agent(p_actor uuid, p_id uuid, p_data jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := coalesce(p_id, gen_random_uuid()); d ai.agents := jsonb_populate_record(null::ai.agents, p_data);
begin
  perform private.require_operator(p_actor);
  if exists (select 1 from ai.agents where code = d.code and id <> v_id) then raise exception 'Ce code est déjà utilisé.'; end if;
  if d.model_id is not null and not exists (select 1 from ai.models where id = d.model_id) then raise exception 'Modèle introuvable.' using errcode = 'P0002'; end if;
  if p_id is null then
    insert into ai.agents (id, code, name, purpose, instructions, tools, strategy, min_quality, model_id, max_steps, max_output_tokens, is_active)
    values (v_id, d.code, d.name, d.purpose, d.instructions, d.tools, d.strategy, d.min_quality, d.model_id, d.max_steps, d.max_output_tokens, d.is_active);
  else
    update ai.agents set code = d.code, name = d.name, purpose = d.purpose, instructions = d.instructions, tools = d.tools, strategy = d.strategy, min_quality = d.min_quality,
      model_id = d.model_id, max_steps = d.max_steps, max_output_tokens = d.max_output_tokens, is_active = d.is_active, version = version + 1 where id = p_id;
    if not found then raise exception 'Agent introuvable.' using errcode = 'P0002'; end if;
  end if;
  -- The audit keeps each version of the instructions.
  perform private.log_ai(p_actor, 'ai_agent.saved', 'ai_agent', v_id, p_data);
  return v_id;
end $$;

create function ai.model_to_check(p_actor uuid, p_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_operator(p_actor);
  return (select jsonb_build_object('id', m.id, 'model', m.model, 'provider', p.code, 'protocol', p.protocol, 'base_url', p.base_url, 'context_tokens', m.context_tokens, 'confidential', false,
    'allowed', m.is_free or private.setting_on(null, 'ai.paid_allowed'))
    from ai.models m join ai.providers p on p.id = m.provider_id where m.id = p_id);
end $$;

create function ai.record_check(p_id uuid, p_ok boolean, p_ms int, p_message text) returns void language sql security definer set search_path = '' as $$
  update ai.models set checked_at = now(), check_ok = p_ok, check_ms = p_ms, check_message = left(p_message, 300) where id = p_id
$$;

-- People -----------------------------------------------------------------------------------------

create function ai.overview(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('refusal', private.ai_refusal(p_tenant, p_actor),
    'agents', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'purpose', a.purpose, 'available', private.ai_models(p_tenant, a) <> '[]') order by a.name), '[]') from ai.agents a where a.is_active),
    'runs', (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]') from (select r.id, a.name as agent, r.status, left(r.question, 160) as question, r.created_at, r.schedule_id is not null as scheduled,
        (select count(*) from ai.proposals p where p.run_id = r.id and p.status = 'pending') as pending
      from ai.runs r join ai.agents a on a.id = r.agent_id where r.tenant_id = p_tenant and r.user_id = p_actor and r.question is not null order by r.created_at desc limit 50) x),
    'schedules', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'agent_id', a.id, 'agent', a.name, 'question', s.question, 'frequency', s.frequency, 'hour', s.hour, 'next_run_at', s.next_run_at, 'is_active', s.is_active)
      order by s.next_run_at), '[]') from ai.schedules s join ai.agents a on a.id = s.agent_id where s.tenant_id = p_tenant and s.user_id = p_actor),
    'usage', case when private.has_permission(p_tenant, p_actor, 'ai.read') then jsonb_build_object('budget', least(private.setting_number(p_tenant, 'ai.tenant_budget'), private.setting_number(null, 'ai.tenant_max_budget')),
      'paid_allowed', private.setting_on(null, 'ai.paid_allowed'),
      'people', (select coalesce(jsonb_agg(to_jsonb(x) order by x.cost desc, x.runs desc), '[]') from (select private.email_of(r.user_id) as name, count(distinct r.id) as runs,
          sum(s.input_tokens + s.output_tokens) as tokens, sum(s.cost) as cost from ai.run_steps s join ai.runs r on r.id = s.run_id
        where s.tenant_id = p_tenant and s.created_at >= private.ai_month() group by r.user_id) x)) end);
end $$;

create function private.new_ai_run(p_tenant uuid, p_user uuid, p_agent uuid, p_question text, p_previous uuid, p_schedule uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare a ai.agents; v_id uuid; v_refusal text := private.ai_refusal(p_tenant, p_user);
begin
  if v_refusal is not null then raise exception '%', v_refusal; end if;
  select * into a from ai.agents where id = p_agent and is_active;
  if a.id is null then raise exception 'Agent introuvable.' using errcode = 'P0002'; end if;
  perform pg_advisory_xact_lock(hashtext('ai' || p_user::text));
  if (select count(*) from ai.runs where user_id = p_user and created_at >= date_trunc('day', now())) >= private.setting_number(null, 'ai.daily_runs') then
    raise exception 'Vous avez atteint le nombre de demandes autorisé pour aujourd''hui.';
  end if;
  if private.ai_models(p_tenant, a) = '[]' then raise exception 'Aucun modèle n''est disponible pour cet agent : budget ou quota atteint, ou modèle désactivé.'; end if;
  insert into ai.runs (tenant_id, user_id, agent_id, agent_version, question, previous_id, schedule_id) values (p_tenant, p_user, a.id, a.version, p_question, p_previous, p_schedule) returning id into v_id;
  perform private.log(p_tenant, p_user, 'ai_run.started', 'ai_run', v_id, jsonb_build_object('name', a.name));
  return v_id;
end $$;

create function ai.start_run(p_tenant uuid, p_actor uuid, p_agent uuid, p_question text, p_previous uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  if p_previous is not null and not exists (select 1 from ai.runs where id = p_previous and tenant_id = p_tenant and user_id = p_actor and agent_id = p_agent and status = 'done') then
    raise exception 'Échange introuvable.' using errcode = 'P0002';
  end if;
  return private.new_ai_run(p_tenant, p_actor, p_agent, p_question, p_previous, null);
end $$;

-- An exchange is only shown to the person who asked.
create function private.own_ai_run(p_tenant uuid, p_actor uuid, p_id uuid) returns ai.runs language plpgsql stable set search_path = '' as $$
declare r ai.runs;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into r from ai.runs where id = p_id and tenant_id = p_tenant and user_id = p_actor and question is not null;
  if r.id is null then raise exception 'Échange introuvable.' using errcode = 'P0002'; end if;
  return r;
end $$;

create function private.ai_history(p_run uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  with recursive chain as (select id, previous_id, question, answer, confidential, 0 as depth from ai.runs where id = p_run
    union all select r.id, r.previous_id, r.question, r.answer, r.confidential, c.depth + 1 from ai.runs r join chain c on r.id = c.previous_id where c.depth < 10)
  select coalesce(jsonb_agg(jsonb_build_object('question', question, 'answer', answer, 'confidential', confidential) order by depth desc), '[]') from chain where depth > 0 and question is not null and answer is not null
$$;

create function ai.get_run(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r ai.runs := private.own_ai_run(p_tenant, p_actor, p_id);
begin
  return (select jsonb_build_object('id', r.id, 'agent_id', r.agent_id, 'agent', a.name, 'status', r.status, 'question', r.question, 'answer', r.answer, 'error', r.error, 'created_at', r.created_at,
      'model', m.name, 'provider', p.name, 'history', private.ai_history(r.id),
      'steps', (select coalesce(jsonb_agg(jsonb_build_object('kind', s.kind, 'name', s.name, 'ok', s.ok, 'duration_ms', s.duration_ms, 'tokens', s.input_tokens + s.output_tokens, 'cost', s.cost) order by s.id), '[]') from ai.run_steps s where s.run_id = r.id),
      'proposals', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'summary', x.summary, 'status', x.status, 'message', x.message) order by x.created_at), '[]') from ai.proposals x where x.run_id = r.id))
    from ai.agents a left join ai.models m on m.id = r.model_id left join ai.providers p on p.id = m.provider_id where a.id = r.agent_id);
end $$;

create function ai.cancel_run(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare r ai.runs := private.own_ai_run(p_tenant, p_actor, p_id);
begin
  update ai.runs set status = 'cancelled', finished_at = now() where id = r.id and status in ('queued', 'running');
  if not found then raise exception 'Cette demande est déjà terminée.'; end if;
end $$;

-- Erases the texts; the costs stay.
create function ai.erase_run(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare r ai.runs := private.own_ai_run(p_tenant, p_actor, p_id);
begin
  if r.status in ('queued', 'running') then raise exception 'Annulez d''abord cette demande.'; end if;
  delete from ai.proposals where run_id = r.id;
  update ai.runs set question = null, answer = null where id = r.id;
end $$;

-- Takes the decision once. The backend then does what was approved, with the rights of the same person.
create function ai.decide_proposal(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean) returns jsonb language plpgsql security definer set search_path = '' as $$
declare x ai.proposals; r ai.runs; v_refusal text := private.ai_refusal(p_tenant, p_actor);
begin
  select * into x from ai.proposals where id = p_id and tenant_id = p_tenant for update;
  r := private.own_ai_run(p_tenant, p_actor, x.run_id);
  if x.status <> 'pending' then raise exception 'Cette proposition a déjà une réponse.'; end if;
  if p_approved and v_refusal is not null then raise exception '%', v_refusal; end if;
  update ai.proposals set status = case when p_approved then 'running' else 'refused' end, decided_at = now() where id = x.id;
  perform private.log(p_tenant, p_actor, case when p_approved then 'ai_proposal.approved' else 'ai_proposal.refused' end, 'ai_run', r.id, jsonb_build_object('name', x.summary));
  return jsonb_build_object('tool', x.tool, 'input', x.input);
end $$;
create function ai.finish_proposal(p_id uuid, p_ok boolean, p_message text) returns void language sql security definer set search_path = '' as $$
  update ai.proposals set status = case when p_ok then 'done' else 'failed' end, message = left(p_message, 500) where id = p_id and status = 'running'
$$;

create function private.next_ai_time(p_frequency text, p_hour int, p_after timestamptz) returns timestamptz language sql stable set search_path = '' as $$
  select min(t) from (select (d + make_interval(hours => p_hour)) at time zone 'Europe/Paris' as t
    from generate_series(date_trunc('day', p_after at time zone 'Europe/Paris'), date_trunc('day', p_after at time zone 'Europe/Paris') + interval '32 days', interval '1 day') d
    where p_frequency = 'daily' or (p_frequency = 'weekly' and extract(isodow from d) = 1) or (p_frequency = 'monthly' and extract(day from d) = 1)) x where t > p_after
$$;

create function ai.save_schedule(p_tenant uuid, p_actor uuid, p_id uuid, p_agent uuid, p_question text, p_frequency text, p_hour int, p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; v_refusal text := private.ai_refusal(p_tenant, p_actor); v_next timestamptz := private.next_ai_time(p_frequency, p_hour, now());
begin
  perform private.require_member(p_tenant, p_actor);
  if v_refusal is not null then raise exception '%', v_refusal; end if;
  if not exists (select 1 from ai.agents where id = p_agent and is_active) then raise exception 'Agent introuvable.' using errcode = 'P0002'; end if;
  if p_id is null then
    if (select count(*) from ai.schedules where tenant_id = p_tenant and user_id = p_actor) >= 20 then raise exception 'Vous avez déjà 20 demandes planifiées.'; end if;
    insert into ai.schedules (tenant_id, user_id, agent_id, question, frequency, hour, next_run_at, is_active) values (p_tenant, p_actor, p_agent, p_question, p_frequency, p_hour, v_next, p_is_active) returning id into v_id;
  else
    update ai.schedules set agent_id = p_agent, question = p_question, frequency = p_frequency, hour = p_hour, next_run_at = v_next, is_active = p_is_active where id = p_id and tenant_id = p_tenant and user_id = p_actor;
    if not found then raise exception 'Demande planifiée introuvable.' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;
create function ai.delete_schedule(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  delete from ai.schedules where id = p_id and tenant_id = p_tenant and user_id = p_actor;
  if not found then raise exception 'Demande planifiée introuvable.' using errcode = 'P0002'; end if;
end $$;

-- The text of a document, for an agent. Confidential ones need the agreement of the company and an approved provider.
create function ai.read_document(p_tenant uuid, p_actor uuid, p_id uuid, p_confidential boolean) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id);
begin
  if not p_confidential and (d.classification = 'confidential' or d.module_code in ('HR', 'PAYROLL')) then raise exception 'Ce document est confidentiel : l''agent ne peut pas le lire.'; end if;
  return jsonb_build_object('id', d.id, 'title', d.title, 'text', coalesce(left(d.ocr_text, 30000), ''), 'cut', coalesce(length(d.ocr_text), 0) > 30000);
end $$;

-- The worker -------------------------------------------------------------------------------------

-- A run whose worker stopped is not started again: it may already have spent money.
create function ai.claim_run() returns jsonb language plpgsql security definer set search_path = '' as $$
declare r ai.runs; a ai.agents; v_refusal text;
begin
  update ai.runs set status = 'failed', error = 'Le traitement s''est arrêté.', finished_at = now() where status = 'running' and started_at < now() - interval '30 minutes';
  select * into r from ai.runs where status = 'queued' order by created_at for update skip locked limit 1;
  if r.id is null then return null; end if;
  v_refusal := private.ai_refusal(r.tenant_id, r.user_id);
  select * into a from ai.agents where id = r.agent_id;
  if v_refusal is null and not a.is_active then v_refusal := 'Cet agent a été désactivé.'; end if;
  update ai.runs set status = case when v_refusal is null then 'running' else 'failed' end, error = v_refusal, started_at = now(), finished_at = case when v_refusal is not null then now() end where id = r.id;
  if v_refusal is not null then return jsonb_build_object('id', r.id, 'refused', true); end if;
  return jsonb_build_object('id', r.id, 'tenant_id', r.tenant_id, 'user_id', r.user_id, 'question', r.question, 'history', private.ai_history(r.id), 'models', private.ai_models(r.tenant_id, a),
    'company', (select legal_name from platform.tenants where id = r.tenant_id), 'today', billing.today(),
    'agent', jsonb_build_object('name', a.name, 'purpose', a.purpose, 'instructions', a.instructions, 'tools', a.tools, 'max_steps', a.max_steps, 'max_output_tokens', a.max_output_tokens));
end $$;

-- Asked before each call to a model. Null: go on.
create function ai.check_run(p_id uuid, p_model uuid) returns text language plpgsql stable security definer set search_path = '' as $$
declare r ai.runs; a ai.agents;
begin
  select * into r from ai.runs where id = p_id;
  if r.status <> 'running' then return 'cancelled'; end if;
  select * into a from ai.agents where id = r.agent_id;
  return coalesce(private.ai_refusal(r.tenant_id, r.user_id), case when not exists (select 1 from jsonb_array_elements(private.ai_models(r.tenant_id, a)) m where m ->> 'id' = p_model::text)
    then 'Le budget ou le quota de ce modèle est atteint.' end);
end $$;

create function ai.record_step(p_id uuid, p_kind text, p_name text, p_model uuid, p_input int, p_output int, p_ms int, p_ok boolean) returns void language sql security definer set search_path = '' as $$
  insert into ai.run_steps (tenant_id, run_id, kind, name, model_id, input_tokens, output_tokens, cost, duration_ms, ok)
  select r.tenant_id, r.id, p_kind, p_name, p_model, p_input, p_output, coalesce((select (p_input * m.input_price + p_output * m.output_price) / 1000000 from ai.models m where m.id = p_model), 0), p_ms, p_ok
  from ai.runs r where r.id = p_id
$$;

create function ai.propose(p_id uuid, p_tool text, p_summary text, p_input jsonb) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into ai.proposals (tenant_id, run_id, tool, summary, input) select tenant_id, id, p_tool, left(p_summary, 500), p_input from ai.runs where id = p_id and status = 'running';
  if not found then raise exception 'Cette demande est terminée.'; end if;
  if (select count(*) from ai.proposals where run_id = p_id) > 10 then raise exception 'Un agent fait 10 propositions au maximum par demande.'; end if;
end $$;

create function ai.finish_run(p_id uuid, p_model uuid, p_confidential boolean, p_answer text, p_error text) returns void language plpgsql security definer set search_path = '' as $$
declare r ai.runs; v_agent text;
begin
  update ai.runs set status = case when p_error is null then 'done' else 'failed' end, answer = p_answer, error = left(p_error, 500), model_id = p_model, confidential = p_confidential, finished_at = now()
  where id = p_id and status = 'running' returning * into r;
  if r.id is null then return; end if;  -- cancelled meanwhile
  select name into v_agent from ai.agents where id = r.agent_id;
  if r.schedule_id is not null or exists (select 1 from ai.proposals where run_id = r.id) then
    perform private.notify(r.tenant_id, r.user_id, 'agents', case when p_error is null then 'Réponse de l''agent ' else 'Échec de l''agent ' end || v_agent,
      case when exists (select 1 from ai.proposals where run_id = r.id) then 'Des propositions attendent votre accord' else '' end, null, r.id);
  end if;
end $$;

-- Every minute: starts what is due and erases old texts.
create function ai.run_schedules() returns void language plpgsql security definer set search_path = '' as $$
declare s ai.schedules;
begin
  for s in select * from ai.schedules where is_active and next_run_at <= now() for update skip locked loop
    update ai.schedules set next_run_at = private.next_ai_time(s.frequency, s.hour, now()) where id = s.id;
    begin
      perform private.new_ai_run(s.tenant_id, s.user_id, s.agent_id, s.question, null, s.id);
    exception when raise_exception or no_data_found then
      perform private.notify(s.tenant_id, s.user_id, 'agents', 'Demande planifiée non lancée', sqlerrm);
    end;
  end loop;
  delete from ai.proposals p using ai.runs r where r.id = p.run_id and r.finished_at < now() - make_interval(days => private.setting_number(r.tenant_id, 'ai.retention_days')::int);
  update ai.runs set question = null, answer = null where question is not null and finished_at < now() - make_interval(days => private.setting_number(tenant_id, 'ai.retention_days')::int);
end $$;

-- Examples, switched off. The Pilot can change or add to them.
insert into ai.agents (code, name, purpose, instructions, tools) values
  ('documents', 'Assistant documents', 'Retrouve et résume les documents de l''entreprise.', 'Cherche les documents utiles, lis-les, puis réponds en citant leur titre. Si rien ne correspond, dis-le.', '{search_documents,read_document}'),
  ('finance', 'Assistant finance', 'Explique l''activité, les ventes et les factures en retard.', 'Utilise les rapports. Donne les montants tels qu''ils sont et précise toujours la période. Ne donne pas de conseil fiscal ou juridique.', '{run_report}'),
  ('projects', 'Assistant projets', 'Fait le point sur les projets et propose des tâches.', 'Regarde l''état des projets, signale les retards et propose des tâches quand on te le demande.', '{list_projects,get_project,propose_task}'),
  ('general', 'Assistant général', 'Répond aux questions sur tous les modules auxquels vous avez accès.', 'Choisis les outils utiles à la question, puis réponds simplement.', '{search_documents,read_document,run_report,list_projects,get_project,my_notifications,propose_task,propose_comment}');

do $$ declare t text; f regprocedure; begin
  foreach t in array array['providers', 'models', 'agents', 'schedules', 'runs', 'run_steps', 'proposals'] loop
    execute format('alter table ai.%I enable row level security', t);
    execute format('revoke all on ai.%I from anon, authenticated', t);
  end loop;
  grant usage on schema ai to service_role;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'ai'::regnamespace loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace and proname in ('has_addon', 'ai_refusal', 'ai_month', 'ai_budget_left', 'ai_models', 'require_operator',
      'log_ai', 'new_ai_run', 'own_ai_run', 'ai_history', 'next_ai_time') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
