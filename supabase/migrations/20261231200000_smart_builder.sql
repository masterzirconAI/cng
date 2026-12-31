-- Smart Workflow and Smart Structure: a company describes in words what it needs, an agent prepares it, a person approves it.
--
-- A structure is a business object with its fields and its rights (for example « Demande de matériel »).
-- Members fill in records of it. An approval circuit can apply to them, exactly as for an order or an expense.
-- Nothing here depends on artificial intelligence: structures can also be written by hand.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

create table workflow.structures (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  name text not null,
  description text not null default '',
  fields jsonb not null check (jsonb_typeof(fields) = 'array' and jsonb_array_length(fields) between 1 and 40),  -- the first one is the title of a record
  amount_field text,                                                         -- compared with the threshold of the circuits
  read_access text not null default 'author' check (read_access in ('author', 'roles', 'everyone')),  -- who sees the records of others
  read_roles uuid[] not null default '{}',
  write_roles uuid[] not null default '{}',                                  -- empty: every member can add a record
  is_active boolean not null default true,
  next_number integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id)
);
create unique index idx_structures_name on workflow.structures (tenant_id, lower(name));

create table workflow.records (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  structure_id uuid not null,
  entity_id uuid not null,
  number integer not null,
  title text not null,
  data jsonb not null,
  status text not null default 'open' check (status in ('open', 'pending', 'approved', 'rejected')),  -- open: no circuit
  decision_comment text not null default '',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (structure_id, number),
  foreign key (tenant_id, structure_id) references workflow.structures (tenant_id, id) on delete cascade,
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id)
);
create index idx_records_structure on workflow.records (tenant_id, structure_id, created_at desc);
create index idx_records_entity on workflow.records (tenant_id, entity_id);
create index idx_records_author on workflow.records (created_by);

-- Prompts to complete: the words between [brackets] are asked one by one. Those of CNG have no tenant.
create table workflow.prompt_models (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references platform.tenants(id) on delete cascade,
  kind text not null check (kind in ('workflow', 'structure')),
  name text not null,
  prompt text not null,
  position integer not null default 100
);
create index idx_prompt_models_tenant on workflow.prompt_models (tenant_id);

insert into workflow.prompt_models (kind, name, prompt, position) values
  ('workflow', 'Validation des achats par montant', 'Les commandes fournisseurs à partir de [montant en euros] € doivent être validées par [premier valideur], puis par [second valideur].', 1),
  ('workflow', 'Congés longs', 'Les congés d''au moins [nombre de jours] jours doivent être validés par le responsable direct, puis par [rôle ou personne].', 2),
  ('workflow', 'Notes de frais', 'Les notes de frais à partir de [montant en euros] € doivent être validées par le responsable direct, puis par [rôle ou personne].', 3),
  ('workflow', 'Factures fournisseurs', 'Toutes les factures fournisseurs doivent être validées par [rôle ou personne] avant le paiement.', 4),
  ('structure', 'Demande interne avec validation', 'Je veux un formulaire « [nom de la demande] » que tous les salariés peuvent remplir, avec : [informations à saisir]. Chaque demande doit être validée par [valideur].', 1),
  ('structure', 'Registre ou inventaire', 'Je veux un registre de [ce que vous suivez], avec pour chaque élément : [informations à saisir]. Il est tenu par [rôle] et visible par [qui peut le voir].', 2),
  ('structure', 'Signalement ou incident', 'Je veux un formulaire pour signaler [type d''incident], avec le lieu, la date, la gravité, une description et [autres informations]. Seul le rôle [rôle] voit tous les signalements.', 3),
  ('structure', 'Suivi de contrats ou d''échéances', 'Je veux suivre [type de contrats], avec le nom, la date de début, la date de fin, le montant annuel et la personne responsable. Le tout est visible par [rôle].', 4);

-- Circuits also apply to the records of a structure.
alter table workflow.circuits add column structure_id uuid, drop constraint circuits_subject_check,
  add constraint circuits_subject_check check (subject in ('purchase_order', 'supplier_invoice', 'expense', 'leave', 'record')),
  add constraint circuits_structure_check check ((subject = 'record') = (structure_id is not null)),
  add foreign key (tenant_id, structure_id) references workflow.structures (tenant_id, id) on delete cascade;
create index idx_circuits_structure on workflow.circuits (tenant_id, structure_id);

-- Rights ------------------------------------------------------------------------------------------

-- A role held for the whole company, or for this entity.
create function private.holds_role(p_tenant uuid, p_user uuid, p_entity uuid, p_roles uuid[]) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from iam.tenant_memberships m join iam.member_roles mr on mr.membership_id = m.id
    where m.tenant_id = p_tenant and m.user_id = p_user and m.status = 'active' and (mr.entity_id is null or mr.entity_id = p_entity) and (p_roles is null or mr.role_id = any (p_roles)))
$$;
create function private.can_add_record(s workflow.structures, p_user uuid, p_entity uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select private.has_permission(s.tenant_id, p_user, 'workflow.manage', p_entity) or private.holds_role(s.tenant_id, p_user, p_entity, case when s.write_roles <> '{}' then s.write_roles end)
$$;
create function private.can_read_records(s workflow.structures, p_user uuid, p_entity uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select private.has_permission(s.tenant_id, p_user, 'workflow.manage', p_entity)
    or (s.read_access = 'everyone' and private.holds_role(s.tenant_id, p_user, p_entity, null))
    or (s.read_access = 'roles' and private.holds_role(s.tenant_id, p_user, p_entity, s.read_roles))
$$;
-- What the caller can read in one structure.
create function private.readable_records(s workflow.structures, p_user uuid) returns setof workflow.records language sql stable security definer set search_path = '' as $$
  select r.* from workflow.records r where r.tenant_id = s.tenant_id and r.structure_id = s.id and (r.created_by = p_user
    or r.entity_id in (select e.id from core.entities e where e.tenant_id = s.tenant_id and private.can_read_records(s, p_user, e.id)))
$$;
-- Its author, or whoever both adds and reads. What was approved no longer changes.
create function private.can_edit_record(s workflow.structures, r workflow.records, p_user uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select r.status <> 'approved' and s.is_active and private.can_add_record(s, p_user, r.entity_id) and (r.created_by = p_user or private.can_read_records(s, p_user, r.entity_id))
$$;

create function private.find_structure(p_tenant uuid, p_id uuid) returns workflow.structures language plpgsql stable security definer set search_path = '' as $$
declare s workflow.structures;
begin
  select * into s from workflow.structures where tenant_id = p_tenant and id = p_id;
  if s.id is null then raise exception 'Objet introuvable.' using errcode = 'P0002'; end if;
  return s;
end $$;

-- Structures ----------------------------------------------------------------------------------------

create function private.check_roles(p_tenant uuid, p_roles uuid[]) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if exists (select 1 from unnest(p_roles) x where not exists (select 1 from iam.roles where id = x and (tenant_id is null or tenant_id = p_tenant) and code <> 'platform_admin')) then
    raise exception 'Rôle introuvable.' using errcode = 'P0002';
  end if;
end $$;

-- p_circuit: {"minimum", "steps"} creates the approval circuit at the same time.
create function workflow.save_structure(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb, p_circuit jsonb default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare s workflow.structures; d workflow.structures := jsonb_populate_record(null::workflow.structures, p_data); f jsonb; v_old jsonb; v_id uuid := coalesce(p_id, gen_random_uuid()); v_has_records boolean;
begin
  perform private.require_right(p_tenant, p_actor, 'workflow.manage', 'workflows');
  if exists (select 1 from workflow.structures where tenant_id = p_tenant and lower(name) = lower(d.name) and id <> v_id) then raise exception 'Un objet porte déjà le nom « % ».', d.name; end if;
  perform private.check_roles(p_tenant, d.read_roles || d.write_roles);
  if d.read_access = 'roles' and d.read_roles = '{}' then raise exception 'Choisissez les rôles qui voient toutes les fiches.'; end if;
  if (select count(distinct x ->> 'code') from jsonb_array_elements(d.fields) x) <> jsonb_array_length(d.fields) then raise exception 'Deux champs ont le même code.'; end if;
  for f in select * from jsonb_array_elements(d.fields) loop
    if f ->> 'kind' = 'link' and not exists (select 1 from workflow.structures where tenant_id = p_tenant and id = (f ->> 'structure_id')::uuid) then raise exception 'Choisissez l''objet lié du champ « % ».', f ->> 'label'; end if;
  end loop;
  if d.amount_field is not null and not exists (select 1 from jsonb_array_elements(d.fields) x where x ->> 'code' = d.amount_field and x ->> 'kind' in ('number', 'amount')) then
    raise exception 'Le montant comparé aux seuils doit être un champ de type nombre ou montant.';
  end if;
  if p_id is null then
    if (select count(*) from workflow.structures where tenant_id = p_tenant) >= 100 then raise exception 'Une entreprise peut créer 100 objets au maximum.'; end if;
    insert into workflow.structures (id, tenant_id, name, description, fields, amount_field, read_access, read_roles, write_roles, is_active)
    values (v_id, p_tenant, d.name, d.description, d.fields, d.amount_field, d.read_access, d.read_roles, d.write_roles, d.is_active);
  else
    select * into s from workflow.structures where tenant_id = p_tenant and id = p_id for update;
    if s.id is null then raise exception 'Objet introuvable.' using errcode = 'P0002'; end if;
    v_has_records := exists (select 1 from workflow.records where structure_id = p_id);
    -- Existing values keep their meaning: a field can be added, renamed or removed, not changed into another kind.
    for f in select * from jsonb_array_elements(d.fields) loop
      select x into v_old from jsonb_array_elements(s.fields) x where x ->> 'code' = f ->> 'code';
      if v_has_records and v_old is not null and (v_old ->> 'kind', v_old ->> 'structure_id') is distinct from (f ->> 'kind', f ->> 'structure_id') then
        raise exception 'Le champ « % » contient déjà des données : son type ne peut plus changer.', f ->> 'label';
      end if;
    end loop;
    update workflow.structures set name = d.name, description = d.description, fields = d.fields, amount_field = d.amount_field, read_access = d.read_access, read_roles = d.read_roles,
      write_roles = d.write_roles, is_active = d.is_active, updated_at = now() where id = p_id;
  end if;
  perform private.log(p_tenant, p_actor, 'structure.saved', 'structure', v_id, p_data);
  if p_circuit is not null then
    perform workflow.save_circuit(p_tenant, p_actor, null, left('Validation : ' || d.name, 200), 'record', null, (p_circuit ->> 'minimum')::numeric, p_circuit -> 'steps', true, v_id);
  end if;
  return v_id;
end $$;

-- Only an empty one: otherwise it is switched off, and its records stay readable.
create function workflow.delete_structure(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare s workflow.structures;
begin
  perform private.require_member(p_tenant, p_actor);
  if not private.has_permission(p_tenant, p_actor, 'workflow.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  select * into s from workflow.structures where tenant_id = p_tenant and id = p_id for update;
  if s.id is null then raise exception 'Objet introuvable.' using errcode = 'P0002'; end if;
  if exists (select 1 from workflow.records where structure_id = p_id) then raise exception 'Cet objet contient des fiches. Désactivez-le plutôt.'; end if;
  if exists (select 1 from workflow.structures x, jsonb_array_elements(x.fields) f where x.tenant_id = p_tenant and x.id <> p_id and f ->> 'structure_id' = p_id::text) then raise exception 'Un autre objet est lié à celui-ci.'; end if;
  delete from workflow.structures where id = p_id;
  perform private.log(p_tenant, p_actor, 'structure.deleted', 'structure', p_id, jsonb_build_object('name', s.name));
end $$;

create function private.structure_json(s workflow.structures) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', s.id, 'name', s.name, 'description', s.description, 'fields', s.fields, 'amount_field', s.amount_field, 'read_access', s.read_access,
    'read_roles', s.read_roles, 'write_roles', s.write_roles, 'is_active', s.is_active)
$$;

-- For the screen that creates: what exists, the prompts, and the agents that can prepare something.
create function workflow.builder(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  if not private.has_permission(p_tenant, p_actor, 'workflow.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object('licensed', private.tenant_has_feature(p_tenant, 'workflows'), 'refusal', private.ai_refusal(p_tenant, p_actor),
    'agents', (select coalesce(jsonb_object_agg(x.kind, jsonb_build_object('id', a.id, 'available', private.ai_models(p_tenant, a) <> '[]')), '{}')
      from (values ('workflow', 'smart_workflow'), ('structure', 'smart_structure')) x(kind, code) join ai.agents a on a.code = x.code and a.is_active),
    'models', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'name', name, 'prompt', prompt, 'own', tenant_id is not null) order by tenant_id is null, position, name), '[]')
      from workflow.prompt_models where tenant_id is null or tenant_id = p_tenant),
    'structures', (select coalesce(jsonb_agg(private.structure_json(s) || jsonb_build_object('records', (select count(*) from workflow.records where structure_id = s.id),
      'circuits', (select count(*) from workflow.circuits where structure_id = s.id and is_active)) order by s.name), '[]') from workflow.structures s where s.tenant_id = p_tenant),
    'roles', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'code', code) order by name), '[]') from iam.roles where (tenant_id is null or tenant_id = p_tenant) and code <> 'platform_admin'));
end $$;

create function workflow.save_prompt_model(p_tenant uuid, p_actor uuid, p_id uuid, p_kind text, p_name text, p_prompt text) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.require_right(p_tenant, p_actor, 'workflow.manage', 'workflows');
  if p_id is null then
    if (select count(*) from workflow.prompt_models where tenant_id = p_tenant) >= 100 then raise exception 'Une entreprise peut enregistrer 100 modèles au maximum.'; end if;
    insert into workflow.prompt_models (tenant_id, kind, name, prompt) values (p_tenant, p_kind, p_name, p_prompt) returning id into v_id;
  else
    update workflow.prompt_models set kind = p_kind, name = p_name, prompt = p_prompt where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Modèle introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'prompt_model.saved', 'prompt_model', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;
create function workflow.delete_prompt_model(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform private.require_right(p_tenant, p_actor, 'workflow.manage', 'workflows');
  delete from workflow.prompt_models where tenant_id = p_tenant and id = p_id returning name into v_name;
  if v_name is null then raise exception 'Modèle introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'prompt_model.deleted', 'prompt_model', p_id, jsonb_build_object('name', v_name));
end $$;

-- Records -------------------------------------------------------------------------------------------

-- Keeps only the known fields, each with a value of its kind. Values of removed fields are kept from the previous version.
create function private.check_record(s workflow.structures, p_actor uuid, p_data jsonb, p_before jsonb) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare f jsonb; v text; v_out jsonb := p_before; v_code text; v_label text; v_ok boolean; t workflow.structures;
begin
  for f in select * from jsonb_array_elements(s.fields) loop
    v_code := f ->> 'code'; v_label := f ->> 'label';
    if jsonb_typeof(p_data -> v_code) in ('object', 'array') then raise exception 'La valeur de « % » n''est pas valable.', v_label; end if;
    v := nullif(trim(p_data ->> v_code), '');
    if v is null or (f ->> 'kind' = 'boolean' and v = 'false') then
      if (f ->> 'required')::boolean then raise exception 'Remplissez « % ».', v_label; end if;
      v_out := v_out || jsonb_build_object(v_code, case when f ->> 'kind' = 'boolean' then to_jsonb(false) else 'null'::jsonb end);
      continue;
    end if;
    v_ok := case f ->> 'kind'
      when 'text' then length(v) <= 200
      when 'long_text' then length(v) <= 5000
      when 'email' then length(v) <= 200 and v ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      when 'number' then v ~ '^-?\d{1,12}(\.\d{1,6})?$'
      when 'amount' then v ~ '^-?\d{1,12}(\.\d{1,2})?$'
      when 'boolean' then v = 'true'
      when 'date' then v ~ '^\d{4}-\d{2}-\d{2}$' and pg_input_is_valid(v, 'date')
      when 'choice' then f -> 'options' ? v
      when 'person' then pg_input_is_valid(v, 'uuid') and (v = p_before ->> v_code or private.is_active_member(s.tenant_id, case when pg_input_is_valid(v, 'uuid') then v::uuid end))
      when 'link' then pg_input_is_valid(v, 'uuid')
      else false end;
    if v_ok and f ->> 'kind' = 'link' and v is distinct from p_before ->> v_code then
      t := private.find_structure(s.tenant_id, (f ->> 'structure_id')::uuid);
      v_ok := exists (select 1 from private.readable_records(t, p_actor) r where r.id = v::uuid);
    end if;
    if not coalesce(v_ok, false) then raise exception 'La valeur de « % » n''est pas valable.', v_label; end if;
    v_out := v_out || jsonb_build_object(v_code, case when f ->> 'kind' in ('number', 'amount') then to_jsonb(v::numeric) when f ->> 'kind' = 'boolean' then to_jsonb(true) else to_jsonb(v) end);
  end loop;
  return v_out;
end $$;

-- As written for a person. p_actor null: a link shows its number only.
create function private.record_value(p_tenant uuid, p_actor uuid, f jsonb, p_value text) returns text language plpgsql stable security definer set search_path = '' as $$
declare r workflow.records; s workflow.structures;
begin
  if p_value is null then return null; end if;
  case f ->> 'kind'
    when 'amount' then return private.euros(p_value::numeric);
    when 'number' then return replace(p_value, '.', ',');
    when 'date' then return private.day(p_value::date);
    when 'boolean' then return case when p_value = 'true' then 'Oui' else 'Non' end;
    when 'person' then return coalesce(private.email_of(p_value::uuid), 'Compte supprimé');
    when 'link' then
      select * into r from workflow.records where tenant_id = p_tenant and id = p_value::uuid;
      if r.id is null then return 'Fiche supprimée'; end if;
      select * into s from workflow.structures where id = r.structure_id;
      return 'n° ' || r.number || case when p_actor is not null and (r.created_by = p_actor or private.can_read_records(s, p_actor, r.entity_id)) then ' ' || r.title else '' end;
    else return p_value;
  end case;
end $$;

create function private.record_json(s workflow.structures, r workflow.records, p_actor uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'number', r.number, 'title', r.title, 'entity_id', r.entity_id, 'status', r.status, 'decision_comment', r.decision_comment, 'data', r.data,
    'shown', (select jsonb_object_agg(f ->> 'code', private.record_value(s.tenant_id, p_actor, f, r.data ->> (f ->> 'code'))) from jsonb_array_elements(s.fields) f),
    'author', private.email_of(r.created_by), 'created_at', r.created_at, 'updated_at', r.updated_at, 'can_edit', private.can_edit_record(s, r, p_actor))
$$;

-- The structures the caller can use or read.
create function workflow.list_structures(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'description', x.description, 'fields', x.fields, 'is_active', x.is_active, 'entities', x.entities) order by x.name), '[]')
    from (select s.*, (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name) order by e.name), '[]') from core.entities e
        where e.tenant_id = p_tenant and e.is_active and s.is_active and private.tenant_has_feature(p_tenant, 'workflows') and private.can_add_record(s, p_actor, e.id)) as entities
      from workflow.structures s where s.tenant_id = p_tenant) x
    where x.entities <> '[]' or exists (select 1 from core.entities e, workflow.structures s where e.tenant_id = p_tenant and s.id = x.id and private.can_read_records(s, p_actor, e.id))
      or exists (select 1 from workflow.records r where r.structure_id = x.id and r.created_by = p_actor));
end $$;

create function workflow.list_records(p_tenant uuid, p_actor uuid, p_structure uuid, p_search text, p_status text, p_offset int, p_limit int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s workflow.structures;
begin
  perform private.require_member(p_tenant, p_actor);
  s := private.find_structure(p_tenant, p_structure);
  return (with found as (select * from private.readable_records(s, p_actor) r where (p_status is null or r.status = p_status)
      and (p_search = '' or r.number::text = p_search or exists (select 1 from jsonb_array_elements(s.fields) f where strpos(lower(r.data ->> (f ->> 'code')), lower(p_search)) > 0)))
    select jsonb_build_object('total', (select count(*) from found),
      'items', (select coalesce(jsonb_agg(private.record_json(s, x, p_actor) order by x.number desc), '[]') from (select * from found order by number desc offset p_offset limit p_limit) x)));
end $$;

create function workflow.get_record(p_tenant uuid, p_actor uuid, p_structure uuid, p_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s workflow.structures; r workflow.records;
begin
  perform private.require_member(p_tenant, p_actor);
  s := private.find_structure(p_tenant, p_structure);
  select * into r from private.readable_records(s, p_actor) x where x.id = p_id;
  if r.id is null then raise exception 'Fiche introuvable.' using errcode = 'P0002'; end if;
  return private.record_json(s, r, p_actor);
end $$;

-- People and records that the fields can point to.
create function workflow.record_choices(p_tenant uuid, p_actor uuid, p_structure uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s workflow.structures;
begin
  perform private.require_member(p_tenant, p_actor);
  s := private.find_structure(p_tenant, p_structure);
  if not exists (select 1 from core.entities e where e.tenant_id = p_tenant and private.can_add_record(s, p_actor, e.id)) then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object(
    'people', case when exists (select 1 from jsonb_array_elements(s.fields) f where f ->> 'kind' = 'person') then (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'name', private.email_of(m.user_id)) order by private.email_of(m.user_id)), '[]')
      from iam.tenant_memberships m where m.tenant_id = p_tenant and m.status = 'active' and not private.is_api_key(m.user_id)) else '[]' end,
    'links', (select coalesce(jsonb_object_agg(f ->> 'code', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', 'n° ' || r.number || ' ' || r.title) order by r.number desc), '[]')
        from (select r.* from workflow.structures t cross join lateral private.readable_records(t, p_actor) r where t.tenant_id = p_tenant and t.id = (f ->> 'structure_id')::uuid order by r.number desc limit 500) r)), '{}')
      from jsonb_array_elements(s.fields) f where f ->> 'kind' = 'link'));
end $$;

-- Saving is sending: when a circuit applies, the record waits for its first step. A correction starts the circuit again.
create function workflow.save_record(p_tenant uuid, p_actor uuid, p_structure uuid, p_id uuid, p_entity uuid, p_data jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare s workflow.structures; r workflow.records; v_data jsonb; v_title text;
begin
  perform private.require_member(p_tenant, p_actor, 'workflows');
  select * into s from workflow.structures where tenant_id = p_tenant and id = p_structure for update;  -- also protects the numbering
  if s.id is null then raise exception 'Objet introuvable.' using errcode = 'P0002'; end if;
  if not s.is_active then raise exception 'Ce formulaire n''est plus utilisé.'; end if;
  perform private.check_entity(p_tenant, p_entity);
  if not private.can_add_record(s, p_actor, p_entity) then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p_id is not null then
    select * into r from private.readable_records(s, p_actor) x where x.id = p_id;
    if r.id is null then raise exception 'Fiche introuvable.' using errcode = 'P0002'; end if;
    select * into r from workflow.records where id = p_id for update;
    if r.status = 'approved' then raise exception 'Cette fiche est validée : elle ne peut plus changer.'; end if;
    if not private.can_edit_record(s, r, p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  end if;
  v_data := private.check_record(s, p_actor, p_data, coalesce(r.data, '{}'));
  v_title := left(coalesce(private.record_value(p_tenant, null, s.fields -> 0, v_data ->> (s.fields -> 0 ->> 'code')), 'Sans titre'), 200);
  if p_id is null then
    insert into workflow.records (tenant_id, structure_id, entity_id, number, title, data, created_by) values (p_tenant, s.id, p_entity, s.next_number, v_title, v_data, p_actor) returning * into r;
    update workflow.structures set next_number = next_number + 1 where id = s.id;
  else
    update workflow.records set entity_id = p_entity, title = v_title, data = v_data, status = 'open', decision_comment = '', updated_at = now() where id = p_id returning * into r;
  end if;
  perform private.start_circuit(p_tenant, 'record', r.id, r.entity_id, coalesce((v_data ->> s.amount_field)::numeric, 0), coalesce(r.created_by, p_actor), s.name || ' n° ' || r.number,
    (select left(string_agg((f ->> 'label') || ' : ' || private.record_value(p_tenant, null, f, v_data ->> (f ->> 'code')), E'\n' order by n), 4000) from jsonb_array_elements(s.fields) with ordinality x(f, n)
      where v_data ->> (f ->> 'code') is not null), s.id);
  if private.in_circuit('record', r.id) then update workflow.records set status = 'pending' where id = r.id; end if;
  perform private.log(p_tenant, p_actor, case when p_id is null then 'record.created' else 'record.updated' end, 'record', r.id, jsonb_build_object('name', s.name || ' n° ' || r.number));
  return r.id;
end $$;

create function workflow.delete_record(p_tenant uuid, p_actor uuid, p_structure uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare s workflow.structures; r workflow.records;
begin
  perform private.require_member(p_tenant, p_actor);
  s := private.find_structure(p_tenant, p_structure);
  select * into r from private.readable_records(s, p_actor) x where x.id = p_id;
  if r.id is null then raise exception 'Fiche introuvable.' using errcode = 'P0002'; end if;
  select * into r from workflow.records where id = p_id for update;
  if r.status = 'approved' then raise exception 'Cette fiche est validée : elle ne peut plus être supprimée.'; end if;
  if not private.can_edit_record(s, r, p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  update workflow.requests set status = 'cancelled', closed_at = now() where subject = 'record' and subject_id = p_id and status = 'pending';
  delete from workflow.records where id = p_id;
  perform private.log(p_tenant, p_actor, 'record.deleted', 'record', p_id, jsonb_build_object('name', s.name || ' n° ' || r.number, 'data', r.data));
end $$;

-- Circuits on records ---------------------------------------------------------------------------------

drop function private.start_circuit(uuid, text, uuid, uuid, numeric, uuid, text, text);
create function private.start_circuit(p_tenant uuid, p_subject text, p_id uuid, p_entity uuid, p_value numeric, p_author uuid, p_title text, p_detail text, p_structure uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare c workflow.circuits; r workflow.requests;
begin
  update workflow.requests set status = 'cancelled', closed_at = now() where subject = p_subject and subject_id = p_id and status = 'pending';
  if not private.tenant_has_feature(p_tenant, 'workflows') then return; end if;
  select * into c from workflow.circuits where tenant_id = p_tenant and subject = p_subject and structure_id is not distinct from p_structure and is_active and minimum <= p_value and (entity_id is null or entity_id = p_entity)
    order by entity_id is null, minimum desc, id limit 1;
  if c.id is null then return; end if;
  insert into workflow.requests (tenant_id, circuit_id, circuit_name, subject, subject_id, entity_id, author_id, title, detail, steps)
  values (p_tenant, c.id, c.name, p_subject, p_id, p_entity, p_author, p_title, p_detail, c.steps) returning * into r;
  perform private.notify_circuit(r, 'À valider : ');
end $$;

drop function workflow.save_circuit(uuid, uuid, uuid, text, text, uuid, numeric, jsonb, boolean);
create function workflow.save_circuit(p_tenant uuid, p_actor uuid, p_id uuid, p_name text, p_subject text, p_entity uuid, p_minimum numeric, p_steps jsonb, p_is_active boolean, p_structure uuid default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; s jsonb;
begin
  perform private.require_right(p_tenant, p_actor, 'workflow.manage', 'workflows');
  if p_entity is not null and not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity) then raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  if p_structure is not null and p_minimum > 0 and (private.find_structure(p_tenant, p_structure)).amount_field is null then raise exception 'Cet objet n''a pas de montant à comparer : laissez le seuil à 0.'; end if;
  if p_structure is not null then perform private.find_structure(p_tenant, p_structure); end if;
  for s in select * from jsonb_array_elements(p_steps) loop
    if s ->> 'kind' = 'role' and not exists (select 1 from iam.roles where id = (s ->> 'role_id')::uuid and (tenant_id is null or tenant_id = p_tenant)) then raise exception 'Choisissez le rôle de l''étape « % ».', s ->> 'name'; end if;
    if s ->> 'kind' = 'person' and not coalesce(private.is_active_member(p_tenant, (s ->> 'user_id')::uuid), false) then raise exception 'Choisissez la personne de l''étape « % ».', s ->> 'name'; end if;
  end loop;
  if p_id is null then
    insert into workflow.circuits (tenant_id, name, subject, entity_id, minimum, steps, is_active, structure_id) values (p_tenant, p_name, p_subject, p_entity, p_minimum, p_steps, p_is_active, p_structure) returning id into v_id;
  else
    update workflow.circuits set name = p_name, subject = p_subject, entity_id = p_entity, minimum = p_minimum, steps = p_steps, is_active = p_is_active, structure_id = p_structure where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Circuit introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'circuit.saved', 'circuit', v_id, jsonb_build_object('name', p_name, 'minimum', p_minimum, 'steps', p_steps, 'is_active', p_is_active));
  return v_id;
end $$;

select pg_temp.patch('workflow.list_circuits'::regproc, '''entity_id'', c.entity_id,', '''entity_id'', c.entity_id, ''structure_id'', c.structure_id,',
  '''roles'', (select', '''structures'', (select coalesce(jsonb_agg(jsonb_build_object(''id'', id, ''name'', name, ''has_amount'', amount_field is not null) order by name), ''[]'') from workflow.structures where tenant_id = p_tenant),
    ''roles'', (select');
select pg_temp.patch('workflow.decide'::regproc,
  'when ''leave'' then perform 1 from hr.leave_requests where id = v_subject for update;', 'when ''leave'' then perform 1 from hr.leave_requests where id = v_subject for update;
    when ''record'' then perform 1 from workflow.records where id = v_subject for update;',
  'when ''leave'' then update', 'when ''record'' then update workflow.records set status = v_status, decision_comment = p_comment where id = r.subject_id;
    when ''leave'' then update');

-- The author hears about the result: a record has no module of its own to tell them.
create function private.on_record_decided() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform private.notify(new.tenant_id, new.created_by, 'approvals', (select name from workflow.structures where id = new.structure_id) || ' n° ' || new.number || case new.status when 'approved' then ' : validée' else ' : refusée' end,
    new.decision_comment, null, (select id from workflow.requests where subject = 'record' and subject_id = new.id order by created_at desc limit 1));
  return null;
end $$;
create trigger notify_result after update of status on workflow.records for each row when (old.status = 'pending' and new.status in ('approved', 'rejected')) execute function private.on_record_decided();

-- Agents ----------------------------------------------------------------------------------------------

-- What a proposal creates must be shown in full before it is approved.
select pg_temp.patch('ai.propose'::regproc, 'left(p_summary, 500)', 'left(p_summary, 8000)');

insert into ai.agents (code, name, purpose, instructions, tools, max_steps) values
  ('smart_workflow', 'Smart Workflow', 'Prépare un circuit de validation à partir d''une description.',
   'Lis d''abord l''organisation de l''entreprise avec read_company_setup : les rôles, les personnes, les sociétés, les objets et les circuits qui existent. Prépare ensuite un seul circuit avec propose_circuit, en utilisant seulement ces identifiants. '
   'Si un circuit existant répond déjà au besoin, propose de le modifier plutôt que d''en ajouter un autre. Si un valideur ou un montant est ambigu, pose une question courte au lieu de deviner. '
   'Explique ensuite en quelques phrases ce qui sera créé et ce qui changera pour les équipes.', '{read_company_setup,propose_circuit}', 10),
  ('smart_structure', 'Smart Structure', 'Prépare un objet métier, avec ses champs, son formulaire et ses droits, à partir d''une description.',
   'Lis d''abord l''organisation de l''entreprise avec read_company_setup. Prépare ensuite un seul objet avec propose_structure. Le premier champ sert de titre : un texte court et obligatoire. Choisis le type le plus précis pour chaque champ, '
   'et une liste de choix quand les valeurs sont connues. Limite-toi aux champs utiles : dix au maximum, sauf demande contraire. Si une validation est demandée, donne-la dans le même appel. '
   'Par défaut, chacun ne voit que ses fiches : ouvre l''accès seulement si la personne le demande. Pour modifier un objet qui existe, garde le code des champs conservés. '
   'Explique ensuite en quelques phrases ce qui sera créé et les choix que tu as faits.', '{read_company_setup,propose_structure}', 10);

do $$ declare t text; f regprocedure; begin
  foreach t in array array['structures', 'records', 'prompt_models'] loop
    execute format('alter table workflow.%I enable row level security', t);
    execute format('revoke all on workflow.%I from anon, authenticated', t);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'workflow'::regnamespace loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace and proname in ('holds_role', 'can_add_record', 'can_read_records', 'readable_records', 'can_edit_record', 'find_structure', 'check_roles',
      'structure_json', 'check_record', 'record_value', 'record_json', 'start_circuit', 'on_record_decided') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
