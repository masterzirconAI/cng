-- Leads, contacts, opportunities and activities; projects, milestones, tasks and the time spent on them.
-- As for the other modules, the browser loses its direct access: the backend calls the functions below.

revoke all on all tables in schema crm, projects from anon, authenticated;

insert into iam.permissions (code, module, description) values
  ('crm.read', 'crm', 'Read CRM'), ('projects.read', 'projects', 'Read every project');
insert into iam.role_permissions (role_id, permission_id)
  select rp.role_id, n.id from iam.role_permissions rp join iam.permissions p on p.id = rp.permission_id
  join iam.permissions n on (p.code, n.code) in (('crm.manage', 'crm.read'), ('projects.manage', 'projects.read'))
  on conflict do nothing;
update documents.modules set read_permission = 'crm.read' where code = 'CRM';
update documents.modules set read_permission = 'projects.read' where code = 'PROJECTS';

-- Customers are those of the invoices. These tables pointed to an older, unused list.
alter table crm.contacts drop constraint contacts_tenant_id_customer_id_fkey,
  alter column customer_id set not null,
  add column first_name text not null default '', add column job_title text not null default '', add column notes text not null default '',
  add column is_active boolean not null default true, add column created_at timestamptz not null default now(),
  add foreign key (tenant_id, customer_id) references billing.customers (tenant_id, id);
create index on crm.contacts (tenant_id, customer_id);

alter table crm.leads
  add column phone text not null default '', add column source text not null default '', add column notes text not null default '',
  add column customer_id uuid, add column created_at timestamptz not null default now(),
  add check (status in ('new', 'contacted', 'converted', 'lost')), add check ((status = 'converted') = (customer_id is not null)),
  add foreign key (tenant_id, customer_id) references billing.customers (tenant_id, id);
create index on crm.leads (tenant_id, status, created_at desc);
create index on crm.leads (tenant_id, customer_id);

alter table crm.opportunities drop constraint opportunities_tenant_id_customer_id_fkey,
  alter column customer_id set not null,
  add column entity_id uuid not null, add column owner_user_id uuid references auth.users(id) on delete set null,
  add column expected_close date, add column lost_reason text not null default '', add column notes text not null default '',
  add column closed_at timestamptz, add column created_at timestamptz not null default now(),
  add check (stage in ('qualification', 'proposal', 'negotiation', 'won', 'lost')), add check (expected_value >= 0),
  add check ((stage in ('won', 'lost')) = (closed_at is not null)),
  add foreign key (tenant_id, customer_id) references billing.customers (tenant_id, id),
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id);
create index on crm.opportunities (tenant_id, customer_id);
create index on crm.opportunities (tenant_id, entity_id);
create index on crm.opportunities (tenant_id, lead_id);

create table crm.activities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  customer_id uuid,
  lead_id uuid,
  opportunity_id uuid,
  kind text not null check (kind in ('call', 'email', 'meeting', 'task', 'note')),
  subject text not null check (trim(subject) <> ''),
  notes text not null default '',
  due_on date not null,
  done_at timestamptz,
  assigned_to uuid references auth.users(id) on delete set null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (tenant_id, id),
  check (num_nonnulls(customer_id, lead_id) = 1),
  check (opportunity_id is null or customer_id is not null),
  foreign key (tenant_id, customer_id) references billing.customers (tenant_id, id),
  foreign key (tenant_id, lead_id) references crm.leads (tenant_id, id),
  foreign key (tenant_id, opportunity_id) references crm.opportunities (tenant_id, id)
);
create index on crm.activities (tenant_id, customer_id);
create index on crm.activities (tenant_id, lead_id);
create index on crm.activities (tenant_id, opportunity_id);
create index on crm.activities (tenant_id, due_on) where done_at is null;

alter table billing.documents add column opportunity_id uuid,
  add foreign key (tenant_id, opportunity_id) references crm.opportunities (tenant_id, id);
create index on billing.documents (tenant_id, opportunity_id) where opportunity_id is not null;

alter table projects.projects drop constraint projects_tenant_id_customer_id_fkey,
  add column entity_id uuid not null, add column manager_user_id uuid references auth.users(id) on delete set null,
  add column description text not null default '', add column start_date date, add column end_date date,
  add column budget_hours numeric(10,2) not null default 0 check (budget_hours >= 0), add column opportunity_id uuid,
  add column created_at timestamptz not null default now(),
  add check (status in ('planned', 'active', 'on_hold', 'completed', 'cancelled')), add check (budget_amount >= 0), add check (end_date >= start_date),
  add foreign key (tenant_id, customer_id) references billing.customers (tenant_id, id),
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  add foreign key (tenant_id, opportunity_id) references crm.opportunities (tenant_id, id);
create index on projects.projects (tenant_id, customer_id);
create index on projects.projects (tenant_id, entity_id);
create index on projects.projects (tenant_id, opportunity_id);

create table projects.members (
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  project_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  primary key (project_id, user_id),
  foreign key (tenant_id, project_id) references projects.projects (tenant_id, id) on delete cascade
);
create index on projects.members (tenant_id, user_id);

create table projects.milestones (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  project_id uuid not null,
  name text not null check (trim(name) <> ''),
  due_on date not null,
  reached_on date,
  unique (tenant_id, project_id, id),
  foreign key (tenant_id, project_id) references projects.projects (tenant_id, id) on delete cascade
);

alter table projects.tasks
  add column description text not null default '', add column assignee_user_id uuid references auth.users(id) on delete set null,
  add column milestone_id uuid, add column completed_at timestamptz, add column created_at timestamptz not null default now(),
  add check (status in ('todo', 'in_progress', 'done')), add check (priority in ('low', 'normal', 'high')),
  add check ((status = 'done') = (completed_at is not null)),
  add foreign key (tenant_id, project_id, milestone_id) references projects.milestones (tenant_id, project_id, id) on delete set null (milestone_id);
create index on projects.tasks (tenant_id, project_id, milestone_id);

alter table time_tracking.time_entries add column project_id uuid,
  add foreign key (tenant_id, project_id) references projects.projects (tenant_id, id);
create index on time_tracking.time_entries (tenant_id, project_id) where project_id is not null;

alter table crm.activities enable row level security;
alter table projects.members enable row level security;
alter table projects.milestones enable row level security;
revoke all on crm.activities, projects.members, projects.milestones from anon, authenticated;

-- Shared helpers ------------------------------------------------------------------------------

create function private.email_of(p_user uuid) returns text language sql stable set search_path = '' as $$
  select email from auth.users where id = p_user
$$;

create function private.is_active_member(p_tenant uuid, p_user uuid) returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from iam.tenant_memberships where tenant_id = p_tenant and user_id = p_user and status = 'active')
$$;

create function private.check_customer(p_tenant uuid, p_customer uuid) returns void language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from billing.customers where tenant_id = p_tenant and id = p_customer) then
    raise exception 'Client introuvable.' using errcode = 'P0002';
  end if;
end $$;

create function private.check_entity(p_tenant uuid, p_entity uuid) returns void language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity and is_active) then
    raise exception 'Société introuvable ou inactive.' using errcode = 'P0002';
  end if;
end $$;

create function private.customer_choices(p_tenant uuid) returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'city', city, 'archived', archived) order by name), '[]')
  from billing.customers where tenant_id = p_tenant
$$;

-- CRM -----------------------------------------------------------------------------------------

-- Leads, contacts and customers are shared by the entities. An opportunity belongs to the entity that sells.
create function private.require_crm_read(p_tenant uuid, p_actor uuid) returns void language plpgsql stable set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'crm.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
end $$;

-- Whoever follows a lead or an opportunity must be able to open it.
create function private.check_crm_owner(p_tenant uuid, p_owner uuid, p_entity uuid default null) returns void language plpgsql stable set search_path = '' as $$
begin
  if p_owner is not null and not (case when p_entity is null then private.has_permission_somewhere(p_tenant, p_owner, 'crm.read')
      else private.has_permission(p_tenant, p_owner, 'crm.read', p_entity) end) then
    raise exception 'Cette personne n''a pas accès au CRM de cette société.';
  end if;
end $$;

create function private.opportunity_json(p_actor uuid, o crm.opportunities) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', o.id, 'entity_id', o.entity_id, 'customer_id', o.customer_id, 'customer', c.name, 'name', o.name, 'stage', o.stage,
    'expected_value', o.expected_value, 'probability', o.probability, 'expected_close', o.expected_close, 'owner_user_id', o.owner_user_id,
    'owner', private.email_of(o.owner_user_id), 'lost_reason', o.lost_reason, 'notes', o.notes, 'closed_at', o.closed_at,
    'can_manage', private.has_permission(o.tenant_id, p_actor, 'crm.manage', o.entity_id),
    'can_quote', o.stage not in ('won', 'lost') and private.has_permission(o.tenant_id, p_actor, 'crm.manage', o.entity_id)
      and private.has_permission(o.tenant_id, p_actor, 'finance.manage', o.entity_id) and private.tenant_has_feature(o.tenant_id, 'finance'),
    -- Amounts of quotes stay with those who can read the finances.
    'quotes', case when private.has_permission(o.tenant_id, p_actor, 'finance.read', o.entity_id) then (
      select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'number', d.number, 'status', d.status, 'total_ht', d.total_ht) order by d.created_at), '[]')
      from billing.documents d where d.opportunity_id = o.id) else '[]' end)
  from billing.customers c where c.id = o.customer_id
$$;

create function private.activity_json(p_actor uuid, a crm.activities) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', a.id, 'kind', a.kind, 'subject', a.subject, 'notes', a.notes, 'due_on', a.due_on, 'done_at', a.done_at,
    'customer_id', a.customer_id, 'lead_id', a.lead_id, 'opportunity_id', a.opportunity_id, 'assigned_to', a.assigned_to, 'assignee', private.email_of(a.assigned_to),
    'about', coalesce((select name from billing.customers where id = a.customer_id), (select company_name from crm.leads where id = a.lead_id)),
    'opportunity', (select name from crm.opportunities where id = a.opportunity_id),
    'is_late', a.done_at is null and a.due_on < billing.today(), 'is_mine', a.assigned_to = p_actor)
$$;

create function private.can_see_activity(p_actor uuid, a crm.activities) returns boolean language sql stable set search_path = '' as $$
  select a.opportunity_id is null or (select private.has_permission(o.tenant_id, p_actor, 'crm.read', o.entity_id) from crm.opportunities o where o.id = a.opportunity_id)
$$;

-- What the forms offer: customers, and the people who can follow a deal.
create function crm.choices(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_crm_read(p_tenant, p_actor);
  return jsonb_build_object('customers', private.customer_choices(p_tenant),
    'owners', (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'email', private.email_of(m.user_id)) order by private.email_of(m.user_id)), '[]')
      from iam.tenant_memberships m where m.tenant_id = p_tenant and m.status = 'active' and private.has_permission_somewhere(p_tenant, m.user_id, 'crm.read')));
end $$;

create function crm.list_leads(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_crm_read(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]') from (
    select l.id, l.company_name, coalesce(l.contact_name, '') as contact_name, coalesce(l.email, '') as email, l.phone, l.source, l.notes, l.status,
      l.owner_user_id, private.email_of(l.owner_user_id) as owner, l.customer_id, l.created_at
    from crm.leads l where l.tenant_id = p_tenant order by l.created_at desc limit 500) x);
end $$;

create function crm.save_lead(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r crm.leads := jsonb_populate_record(null::crm.leads, p_data); v_id uuid := p_id; v_status text;
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'crm.manage', 'crm');
  perform private.check_crm_owner(p_tenant, r.owner_user_id);
  if p_id is null then
    insert into crm.leads (tenant_id, company_name) values (p_tenant, r.company_name) returning id into v_id;
  else
    select status into v_status from crm.leads where tenant_id = p_tenant and id = p_id for update;
    if v_status is null then raise exception 'Prospect introuvable.' using errcode = 'P0002'; end if;
    if v_status = 'converted' then raise exception 'Ce prospect est déjà devenu un client.'; end if;
  end if;
  update crm.leads set company_name = r.company_name, contact_name = r.contact_name, email = r.email, phone = r.phone, source = r.source, notes = r.notes,
    status = r.status, owner_user_id = r.owner_user_id where id = v_id;
  perform private.log(p_tenant, p_actor, 'lead.saved', 'lead', v_id, jsonb_build_object('name', r.company_name));
  return v_id;
end $$;

-- The lead becomes a customer (or joins one), with its contact and a first opportunity.
create function crm.convert_lead(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_customer uuid, p_name text, p_expected_value numeric) returns uuid
language plpgsql security definer set search_path = '' as $$
declare l crm.leads; v_customer uuid := p_customer; v_id uuid;
begin
  perform private.require_right(p_tenant, p_actor, 'crm.manage', 'crm', p_entity);
  perform private.check_entity(p_tenant, p_entity);
  select * into l from crm.leads where tenant_id = p_tenant and id = p_id for update;
  if l.id is null then raise exception 'Prospect introuvable.' using errcode = 'P0002'; end if;
  if l.status = 'converted' then raise exception 'Ce prospect est déjà devenu un client.'; end if;
  if v_customer is null then
    insert into billing.customers (tenant_id, name, email, phone) values (p_tenant, l.company_name, coalesce(l.email, ''), l.phone) returning id into v_customer;
  else
    perform private.check_customer(p_tenant, v_customer);
  end if;
  if coalesce(l.contact_name, '') <> '' then
    insert into crm.contacts (tenant_id, customer_id, last_name, email, phone) values (p_tenant, v_customer, l.contact_name, l.email, l.phone);
  end if;
  insert into crm.opportunities (tenant_id, entity_id, customer_id, lead_id, name, expected_value, probability, owner_user_id)
  values (p_tenant, p_entity, v_customer, p_id, p_name, p_expected_value, 20,
    case when private.has_permission(p_tenant, l.owner_user_id, 'crm.read', p_entity) then l.owner_user_id else p_actor end) returning id into v_id;
  update crm.leads set status = 'converted', customer_id = v_customer where id = p_id;
  -- What was planned or noted follows the customer.
  update crm.activities set lead_id = null, customer_id = v_customer where lead_id = p_id;
  perform private.log(p_tenant, p_actor, 'lead.converted', 'lead', p_id, jsonb_build_object('name', l.company_name));
  return v_id;
end $$;

-- Every open opportunity, and the 200 most recently closed.
create function crm.pipeline(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_crm_read(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(private.opportunity_json(p_actor, o) order by o.expected_close nulls last, o.created_at), '[]') from crm.opportunities o
    where o.id in (select id from crm.opportunities where tenant_id = p_tenant and closed_at is null)
      and private.has_permission(p_tenant, p_actor, 'crm.read', o.entity_id)
      or o.id in (select id from crm.opportunities x where x.tenant_id = p_tenant and x.closed_at is not null
        and private.has_permission(p_tenant, p_actor, 'crm.read', x.entity_id) order by x.closed_at desc limit 200));
end $$;

create function private.lock_opportunity(p_tenant uuid, p_actor uuid, p_id uuid) returns crm.opportunities
language plpgsql set search_path = '' as $$
declare o crm.opportunities;
begin
  select * into o from crm.opportunities where tenant_id = p_tenant and id = p_id for update;
  if o.id is null or not private.has_permission(p_tenant, p_actor, 'crm.read', o.entity_id) then
    raise exception 'Opportunité introuvable.' using errcode = 'P0002';
  end if;
  perform private.require_right(p_tenant, p_actor, 'crm.manage', 'crm', o.entity_id);
  return o;
end $$;

create function crm.save_opportunity(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r crm.opportunities := jsonb_populate_record(null::crm.opportunities, p_data); o crm.opportunities; v_id uuid := p_id; v_closed boolean := r.stage in ('won', 'lost');
begin
  if p_id is null then
    perform private.require_right(p_tenant, p_actor, 'crm.manage', 'crm', r.entity_id);
    perform private.check_entity(p_tenant, r.entity_id);
  else
    o := private.lock_opportunity(p_tenant, p_actor, p_id);
    if o.entity_id <> r.entity_id then raise exception 'Une opportunité ne change pas de société.'; end if;
    if o.customer_id <> r.customer_id and (exists (select 1 from billing.documents where opportunity_id = p_id)
        or exists (select 1 from crm.activities where opportunity_id = p_id) or exists (select 1 from projects.projects where opportunity_id = p_id)) then
      raise exception 'Le client ne peut plus changer : des devis, des activités ou un projet y sont liés.';
    end if;
  end if;
  perform private.check_customer(p_tenant, r.customer_id);
  if r.owner_user_id is distinct from o.owner_user_id then perform private.check_crm_owner(p_tenant, r.owner_user_id, r.entity_id); end if;
  if r.stage = 'lost' and trim(r.lost_reason) = '' then raise exception 'Indiquez pourquoi l''opportunité est perdue.'; end if;
  if p_id is null then
    insert into crm.opportunities (tenant_id, entity_id, customer_id, name) values (p_tenant, r.entity_id, r.customer_id, r.name) returning id into v_id;
  end if;
  update crm.opportunities set customer_id = r.customer_id, name = r.name, stage = r.stage, expected_value = r.expected_value,
    probability = case r.stage when 'won' then 100 when 'lost' then 0 else r.probability end, expected_close = r.expected_close,
    owner_user_id = r.owner_user_id, lost_reason = case when r.stage = 'lost' then r.lost_reason else '' end, notes = r.notes,
    closed_at = case when v_closed then case when o.stage = r.stage then o.closed_at else now() end end where id = v_id;
  perform private.log(p_tenant, p_actor, case when v_closed and o.stage is distinct from r.stage then 'opportunity.' || r.stage else 'opportunity.saved' end,
    'opportunity', v_id, jsonb_build_object('name', r.name, 'amount', r.expected_value));
  return v_id;
end $$;

-- A draft quote with one line, to be completed in the invoicing module.
create function crm.quote_opportunity(p_tenant uuid, p_actor uuid, p_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o crm.opportunities := private.lock_opportunity(p_tenant, p_actor, p_id); v_id uuid;
begin
  if o.closed_at is not null then raise exception 'Cette opportunité est close.'; end if;
  v_id := billing.save_document(p_tenant, p_actor, null, jsonb_build_object('kind', 'quote', 'entity_id', o.entity_id, 'customer_id', o.customer_id,
    'lines', jsonb_build_array(jsonb_build_object('description', o.name, 'item_kind', 'service', 'quantity', 1, 'unit', 'forfait', 'unit_price', o.expected_value, 'vat_rate', 20))));
  update billing.documents set opportunity_id = p_id where id = v_id;
  if o.stage = 'qualification' then update crm.opportunities set stage = 'proposal', probability = greatest(probability, 40) where id = p_id; end if;
  perform private.log(p_tenant, p_actor, 'opportunity.quoted', 'opportunity', p_id, jsonb_build_object('name', o.name));
  return v_id;
end $$;

create function crm.save_contact(p_tenant uuid, p_actor uuid, p_id uuid, p_customer uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r crm.contacts := jsonb_populate_record(null::crm.contacts, p_data); v_id uuid := p_id;
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'crm.manage', 'crm');
  if p_id is null then
    perform private.check_customer(p_tenant, p_customer);
    insert into crm.contacts (tenant_id, customer_id, last_name) values (p_tenant, p_customer, r.last_name) returning id into v_id;
  end if;
  update crm.contacts set first_name = r.first_name, last_name = r.last_name, job_title = r.job_title, email = r.email, phone = r.phone, notes = r.notes,
    is_active = r.is_active where tenant_id = p_tenant and customer_id = p_customer and id = v_id;
  if not found then raise exception 'Contact introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'contact.saved', 'contact', v_id, jsonb_build_object('name', trim(r.first_name || ' ' || r.last_name)));
  return v_id;
end $$;

create function crm.save_activity(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r crm.activities := jsonb_populate_record(null::crm.activities, p_data); a crm.activities; o crm.opportunities; v_id uuid := p_id;
  v_done boolean := (p_data ->> 'done')::boolean;
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'crm.manage', 'crm');
  if p_id is not null then
    select * into a from crm.activities where tenant_id = p_tenant and id = p_id for update;
    if a.id is null or not private.can_see_activity(p_actor, a) then raise exception 'Activité introuvable.' using errcode = 'P0002'; end if;
    if a.opportunity_id is not null then perform private.lock_opportunity(p_tenant, p_actor, a.opportunity_id); end if;
  end if;
  if r.opportunity_id is not null then
    o := private.lock_opportunity(p_tenant, p_actor, r.opportunity_id);
    r.customer_id := o.customer_id;
  end if;
  if num_nonnulls(r.customer_id, r.lead_id) <> 1 then raise exception 'Une activité concerne un client ou un prospect.'; end if;
  if r.customer_id is not null then perform private.check_customer(p_tenant, r.customer_id);
  elsif not exists (select 1 from crm.leads where tenant_id = p_tenant and id = r.lead_id) then raise exception 'Prospect introuvable.' using errcode = 'P0002'; end if;
  if r.assigned_to is distinct from a.assigned_to then perform private.check_crm_owner(p_tenant, r.assigned_to, o.entity_id); end if;
  if p_id is null then
    insert into crm.activities (tenant_id, customer_id, lead_id, kind, subject, due_on, created_by)
    values (p_tenant, r.customer_id, r.lead_id, r.kind, r.subject, r.due_on, p_actor) returning id into v_id;
  end if;
  update crm.activities set customer_id = r.customer_id, lead_id = r.lead_id, opportunity_id = r.opportunity_id, kind = r.kind, subject = r.subject, notes = r.notes,
    due_on = r.due_on, assigned_to = r.assigned_to, done_at = case when v_done then coalesce(a.done_at, now()) end where id = v_id;
  return v_id;
end $$;

-- What is still to do, the most urgent first.
create function crm.list_activities(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_crm_read(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(private.activity_json(p_actor, a) order by a.due_on, a.created_at), '[]') from crm.activities a where a.id in (
    select x.id from crm.activities x where x.tenant_id = p_tenant and x.done_at is null and private.can_see_activity(p_actor, x) order by x.due_on, x.created_at limit 500));
end $$;

create function crm.get_customer(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_crm_read(p_tenant, p_actor);
  perform private.check_customer(p_tenant, p_id);
  return (select jsonb_build_object('id', c.id, 'name', c.name, 'email', c.email, 'phone', c.phone, 'address', c.address, 'postal_code', c.postal_code, 'city', c.city, 'siren', c.siren,
      'can_manage', private.has_permission_somewhere(p_tenant, p_actor, 'crm.manage') and private.tenant_has_feature(p_tenant, 'crm'),
      'contacts', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'first_name', x.first_name, 'last_name', x.last_name, 'job_title', x.job_title,
          'email', coalesce(x.email, ''), 'phone', coalesce(x.phone, ''), 'notes', x.notes, 'is_active', x.is_active) order by x.is_active desc, x.last_name), '[]')
        from crm.contacts x where x.tenant_id = p_tenant and x.customer_id = p_id),
      'opportunities', (select coalesce(jsonb_agg(private.opportunity_json(p_actor, o) order by o.created_at desc), '[]') from crm.opportunities o
        where o.tenant_id = p_tenant and o.customer_id = p_id and private.has_permission(p_tenant, p_actor, 'crm.read', o.entity_id)),
      'activities', (select coalesce(jsonb_agg(private.activity_json(p_actor, a) order by a.due_on desc, a.created_at desc), '[]') from crm.activities a where a.id in (
        select x.id from crm.activities x where x.tenant_id = p_tenant and x.customer_id = p_id and private.can_see_activity(p_actor, x) order by x.due_on desc, x.created_at desc limit 200)),
      'documents', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'kind', d.kind, 'status', d.status, 'number', d.number, 'issue_date', d.issue_date,
          'total_ht', d.total_ht, 'total_ttc', d.total_ttc) order by d.issue_date desc, d.created_at desc), '[]') from billing.documents d where d.id in (
        select x.id from billing.documents x where x.tenant_id = p_tenant and x.customer_id = p_id and x.status <> 'draft'
          and private.has_permission(p_tenant, p_actor, 'finance.read', x.entity_id) order by x.issue_date desc, x.created_at desc limit 100)))
    from billing.customers c where c.id = p_id);
end $$;

-- Projects ------------------------------------------------------------------------------------

-- projects.read opens every project of an entity. Without it, the team and the manager see theirs.
create function private.in_project(p_actor uuid, p projects.projects) returns boolean language sql stable set search_path = '' as $$
  select private.is_active_member(p.tenant_id, p_actor) and (p.manager_user_id is not distinct from p_actor
    or exists (select 1 from projects.members where project_id = p.id and user_id = p_actor))
$$;
create function private.can_see_project(p_actor uuid, p projects.projects) returns boolean language sql stable set search_path = '' as $$
  select private.has_permission(p.tenant_id, p_actor, 'projects.read', p.entity_id) or private.in_project(p_actor, p)
$$;
-- The manager of a project runs it: tasks and milestones. Its budget, team and status belong to projects.manage.
create function private.runs_project(p_actor uuid, p projects.projects) returns boolean language sql stable set search_path = '' as $$
  select private.has_permission(p.tenant_id, p_actor, 'projects.manage', p.entity_id)
    or (p.manager_user_id is not distinct from p_actor and private.is_active_member(p.tenant_id, p_actor))
$$;

create function private.open_project(p_tenant uuid, p_actor uuid, p_id uuid, p_write boolean default false) returns projects.projects
language plpgsql set search_path = '' as $$
declare p projects.projects;
begin
  if p_write then select * into p from projects.projects where tenant_id = p_tenant and id = p_id for update;
  else select * into p from projects.projects where tenant_id = p_tenant and id = p_id; end if;
  if p.id is null or not private.can_see_project(p_actor, p) then raise exception 'Projet introuvable.' using errcode = 'P0002'; end if;
  if p_write then
    perform private.require_member(p_tenant, p_actor, 'projects');
    if p.status in ('completed', 'cancelled') then raise exception 'Ce projet est clos.'; end if;
  end if;
  return p;
end $$;

-- Hours count once the timesheet is approved. Those sent and not yet decided are shown apart.
create function private.project_json(p_actor uuid, p projects.projects) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', p.id, 'entity_id', p.entity_id, 'code', p.code, 'name', p.name, 'status', p.status, 'customer_id', p.customer_id,
    'customer', (select name from billing.customers where id = p.customer_id), 'manager_user_id', p.manager_user_id, 'manager', private.email_of(p.manager_user_id),
    'start_date', p.start_date, 'end_date', p.end_date, 'budget_hours', p.budget_hours, 'hours', h.approved, 'pending_hours', h.pending,
    'tasks', t.total, 'tasks_done', t.done, 'is_late', p.status in ('planned', 'active', 'on_hold') and (coalesce(p.end_date < billing.today(), false) or t.late > 0),
    'can_manage', private.has_permission(p.tenant_id, p_actor, 'projects.manage', p.entity_id) and private.tenant_has_feature(p.tenant_id, 'projects'),
    'can_run', p.status not in ('completed', 'cancelled') and private.runs_project(p_actor, p) and private.tenant_has_feature(p.tenant_id, 'projects'))
  from (select count(*) as total, count(*) filter (where status = 'done') as done, count(*) filter (where status <> 'done' and due_at < billing.today()) as late
      from projects.tasks where project_id = p.id) t,
    (select coalesce(sum(e.hours) filter (where s.status = 'approved'), 0) as approved, coalesce(sum(e.hours) filter (where s.status = 'submitted'), 0) as pending
      from time_tracking.time_entries e join time_tracking.timesheets s on s.id = e.timesheet_id where e.tenant_id = p.tenant_id and e.project_id = p.id) h
$$;

create function projects.list_projects(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(private.project_json(p_actor, p) order by p.created_at desc), '[]') from projects.projects p where p.id in (
    select x.id from projects.projects x where x.tenant_id = p_tenant and private.can_see_project(p_actor, x) order by x.created_at desc limit 500));
end $$;

-- What the project form offers.
create function projects.choices(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'projects.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object('customers', private.customer_choices(p_tenant),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', user_id, 'email', private.email_of(user_id)) order by private.email_of(user_id)), '[]')
      from iam.tenant_memberships where tenant_id = p_tenant and status = 'active'));
end $$;

create function projects.get_project(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare p projects.projects; v_all boolean; v_runs boolean;
begin
  p := private.open_project(p_tenant, p_actor, p_id);
  v_all := private.has_permission(p_tenant, p_actor, 'projects.read', p.entity_id);
  v_runs := private.runs_project(p_actor, p);
  return private.project_json(p_actor, p) || jsonb_build_object('description', p.description,
    'budget_amount', case when v_all or v_runs then p.budget_amount end,
    'opportunity_id', p.opportunity_id, 'opportunity', (select name from crm.opportunities where id = p.opportunity_id),
    'team', (select coalesce(jsonb_agg(jsonb_build_object('id', user_id, 'email', private.email_of(user_id)) order by private.email_of(user_id)), '[]') from projects.members where project_id = p_id),
    'milestones', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'name', m.name, 'due_on', m.due_on, 'reached_on', m.reached_on,
        'is_late', m.reached_on is null and m.due_on < billing.today()) order by m.due_on, m.name), '[]') from projects.milestones m where m.project_id = p_id),
    'task_list', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'description', t.description, 'status', t.status, 'priority', t.priority, 'due_on', t.due_at,
        'assignee_user_id', t.assignee_user_id, 'assignee', private.email_of(t.assignee_user_id), 'milestone_id', t.milestone_id,
        'is_late', t.status <> 'done' and coalesce(t.due_at < billing.today(), false), 'is_mine', t.assignee_user_id is not distinct from p_actor)
        order by t.due_at nulls last, t.created_at), '[]') from projects.tasks t where t.project_id = p_id),
    -- Hours of each person: for those who run the project. The others see the total.
    'people', case when v_all or v_runs then (select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'hours', x.approved, 'pending_hours', x.pending) order by x.name), '[]') from (
      select private.employee_name(e) as name, coalesce(sum(t.hours) filter (where s.status = 'approved'), 0) as approved, coalesce(sum(t.hours) filter (where s.status = 'submitted'), 0) as pending
      from time_tracking.time_entries t join time_tracking.timesheets s on s.id = t.timesheet_id join hr.employees e on e.id = s.employee_id
      where t.tenant_id = p_tenant and t.project_id = p_id and s.status in ('approved', 'submitted') group by e.id, private.employee_name(e)) x) else '[]' end);
end $$;

create function projects.save_project(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r projects.projects := jsonb_populate_record(null::projects.projects, p_data); p projects.projects; o crm.opportunities; v_id uuid := p_id;
  v_team uuid[] := array(select jsonb_array_elements_text(p_data -> 'team')::uuid);
begin
  if p_id is not null then
    select * into p from projects.projects where tenant_id = p_tenant and id = p_id for update;
    if p.id is null or not private.can_see_project(p_actor, p) then raise exception 'Projet introuvable.' using errcode = 'P0002'; end if;
    if p.entity_id <> r.entity_id then raise exception 'Un projet ne change pas de société.'; end if;
  end if;
  perform private.require_right(p_tenant, p_actor, 'projects.manage', 'projects', r.entity_id);
  if p_id is null then perform private.check_entity(p_tenant, r.entity_id); end if;
  if exists (select 1 from projects.projects where tenant_id = p_tenant and code = r.code and id is distinct from p_id) then
    raise exception 'Ce code est déjà utilisé.';
  end if;
  if r.end_date < r.start_date then raise exception 'La fin précède le début.'; end if;
  if r.opportunity_id is not null and r.opportunity_id is distinct from p.opportunity_id then
    select * into o from crm.opportunities where tenant_id = p_tenant and id = r.opportunity_id;
    if o.id is null or not private.has_permission(p_tenant, p_actor, 'crm.read', o.entity_id) then raise exception 'Opportunité introuvable.' using errcode = 'P0002'; end if;
    if o.stage <> 'won' or o.entity_id <> r.entity_id or o.customer_id is distinct from r.customer_id then
      raise exception 'Le projet doit suivre une opportunité gagnée, du même client et de la même société.';
    end if;
  end if;
  if r.customer_id is not null then perform private.check_customer(p_tenant, r.customer_id); end if;
  -- Someone who has left may stay on a project, but not join one.
  if exists (select 1 from unnest(v_team || r.manager_user_id) u where u is not null and not private.is_active_member(p_tenant, u)
      and u is distinct from p.manager_user_id and not exists (select 1 from projects.members where project_id = p_id and user_id = u)) then
    raise exception 'Une personne de l''équipe n''est pas membre de l''entreprise.';
  end if;
  if p_id is null then
    insert into projects.projects (tenant_id, entity_id, code, name) values (p_tenant, r.entity_id, r.code, r.name) returning id into v_id;
  end if;
  update projects.projects set code = r.code, name = r.name, description = r.description, status = r.status, customer_id = r.customer_id, manager_user_id = r.manager_user_id,
    start_date = r.start_date, end_date = r.end_date, budget_hours = r.budget_hours, budget_amount = r.budget_amount, opportunity_id = r.opportunity_id where id = v_id;
  delete from projects.members where project_id = v_id and user_id <> all (v_team);
  insert into projects.members (tenant_id, project_id, user_id) select distinct p_tenant, v_id, u from unnest(v_team) u on conflict do nothing;
  perform private.log(p_tenant, p_actor, 'project.saved', 'project', v_id, jsonb_build_object('name', r.name, 'status', r.status));
  return v_id;
end $$;

create function private.run_project(p_tenant uuid, p_actor uuid, p_id uuid) returns projects.projects
language plpgsql set search_path = '' as $$
declare p projects.projects := private.open_project(p_tenant, p_actor, p_id, true);
begin
  if not private.runs_project(p_actor, p) then raise exception 'not_authorized' using errcode = '42501'; end if;
  return p;
end $$;

create function projects.save_task(p_tenant uuid, p_actor uuid, p_project uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare p projects.projects := private.run_project(p_tenant, p_actor, p_project); r projects.tasks := jsonb_populate_record(null::projects.tasks, p_data);
  t projects.tasks; v_id uuid := p_id;
begin
  if p_id is not null then
    select * into t from projects.tasks where project_id = p_project and id = p_id;
    if t.id is null then raise exception 'Tâche introuvable.' using errcode = 'P0002'; end if;
  end if;
  if r.assignee_user_id is distinct from t.assignee_user_id and r.assignee_user_id is not null and not private.in_project(r.assignee_user_id, p) then
    raise exception 'Cette personne ne fait pas partie de l''équipe du projet.';
  end if;
  if r.milestone_id is not null and not exists (select 1 from projects.milestones where project_id = p_project and id = r.milestone_id) then
    raise exception 'Jalon introuvable.' using errcode = 'P0002';
  end if;
  if p_id is null then insert into projects.tasks (tenant_id, project_id, title) values (p_tenant, p_project, r.title) returning id into v_id; end if;
  update projects.tasks set title = r.title, description = r.description, status = r.status, priority = r.priority, due_at = (p_data ->> 'due_on')::date,
    assignee_user_id = r.assignee_user_id, milestone_id = r.milestone_id, completed_at = case when r.status = 'done' then coalesce(t.completed_at, now()) end where id = v_id;
  return v_id;
end $$;

-- The person in charge of a task moves it forward; whoever runs the project can too.
create function projects.set_task_status(p_tenant uuid, p_actor uuid, p_project uuid, p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare p projects.projects := private.open_project(p_tenant, p_actor, p_project, true); t projects.tasks;
begin
  select * into t from projects.tasks where project_id = p_project and id = p_id;
  if t.id is null then raise exception 'Tâche introuvable.' using errcode = 'P0002'; end if;
  if t.assignee_user_id is distinct from p_actor and not private.runs_project(p_actor, p) then raise exception 'not_authorized' using errcode = '42501'; end if;
  update projects.tasks set status = p_status, completed_at = case when p_status = 'done' then coalesce(completed_at, now()) end where id = p_id;
end $$;

create function projects.delete_task(p_tenant uuid, p_actor uuid, p_project uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_title text;
begin
  perform private.run_project(p_tenant, p_actor, p_project);
  delete from projects.tasks where project_id = p_project and id = p_id returning title into v_title;
  if v_title is null then raise exception 'Tâche introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'task.deleted', 'task', p_id, jsonb_build_object('name', v_title));
end $$;

create function projects.save_milestone(p_tenant uuid, p_actor uuid, p_project uuid, p_id uuid, p_name text, p_due_on date, p_reached_on date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.run_project(p_tenant, p_actor, p_project);
  if p_reached_on > billing.today() then raise exception 'La date est dans le futur.'; end if;
  if p_id is null then
    insert into projects.milestones (tenant_id, project_id, name, due_on, reached_on) values (p_tenant, p_project, p_name, p_due_on, p_reached_on) returning id into v_id;
  else
    update projects.milestones set name = p_name, due_on = p_due_on, reached_on = p_reached_on where project_id = p_project and id = p_id;
    if not found then raise exception 'Jalon introuvable.' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;

-- Its tasks stay in the project.
create function projects.delete_milestone(p_tenant uuid, p_actor uuid, p_project uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform private.run_project(p_tenant, p_actor, p_project);
  delete from projects.milestones where project_id = p_project and id = p_id returning name into v_name;
  if v_name is null then raise exception 'Jalon introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'milestone.deleted', 'milestone', p_id, jsonb_build_object('name', v_name));
end $$;

-- Timesheets: a line can be charged to a project of the caller. Same functions as before, with the project.

create or replace function private.timesheet_json(s time_tracking.timesheets) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', s.id, 'employee', private.employee_name(e), 'week', s.period_start, 'status', s.status,
    'decision_comment', s.decision_comment, 'weekly_hours', e.weekly_hours,
    'total', (select coalesce(sum(hours), 0) from time_tracking.time_entries where timesheet_id = s.id),
    'entries', (select coalesce(jsonb_agg(jsonb_build_object('work_date', work_date, 'hours', hours, 'description', coalesce(description, ''),
        'project_id', project_id, 'project', (select code || ' ' || name from projects.projects where id = project_id))
      order by work_date, created_at), '[]') from time_tracking.time_entries where timesheet_id = s.id))
  from hr.employees e where e.id = s.employee_id
$$;

create or replace function hr.time_overview(p_tenant uuid, p_actor uuid, p_week date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := private.employee_of(p_tenant, p_actor);
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', v_me,
    'weekly_hours', (select weekly_hours from hr.employees where id = v_me),
    'sheet', (select private.timesheet_json(s) from time_tracking.timesheets s where s.employee_id = v_me and s.period_start = date_trunc('week', p_week)::date),
    -- The projects the caller can charge time to.
    'projects', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.code || ' ' || p.name) order by p.code), '[]') from projects.projects p
      where p.tenant_id = p_tenant and p.status = 'active' and private.in_project(p_actor, p) and private.tenant_has_feature(p_tenant, 'projects')),
    'to_decide', (select coalesce(jsonb_agg(private.timesheet_json(s) order by s.period_start), '[]') from time_tracking.timesheets s
      where s.tenant_id = p_tenant and s.status = 'submitted'
        and private.can_decide(p_tenant, p_actor, s.employee_id, 'hr.time.approve')));
end $$;

create or replace function hr.save_timesheet(p_tenant uuid, p_actor uuid, p_week date, p_entries jsonb, p_submit boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare s time_tracking.timesheets; v_me uuid; v_week date := date_trunc('week', p_week)::date;
begin
  perform private.require_member(p_tenant, p_actor, 'time_tracking');
  v_me := private.require_employee(p_tenant, p_actor);
  insert into time_tracking.timesheets (tenant_id, employee_id, period_start, period_end) values (p_tenant, v_me, v_week, v_week + 6)
  on conflict (tenant_id, employee_id, period_start, period_end) do nothing;
  select * into s from time_tracking.timesheets where tenant_id = p_tenant and employee_id = v_me and period_start = v_week for update;
  if s.status not in ('draft', 'rejected') then raise exception 'Cette feuille de temps est déjà envoyée.'; end if;
  delete from time_tracking.time_entries where timesheet_id = s.id;
  insert into time_tracking.time_entries (tenant_id, timesheet_id, work_date, hours, description, project_id)
  select p_tenant, s.id, (x ->> 'work_date')::date, (x ->> 'hours')::numeric, x ->> 'description', (x ->> 'project_id')::uuid from jsonb_array_elements(p_entries) x;
  if exists (select 1 from time_tracking.time_entries e left join projects.projects p on p.id = e.project_id and p.tenant_id = p_tenant
      where e.timesheet_id = s.id and e.project_id is not null and not coalesce(p.status = 'active' and private.in_project(p_actor, p), false)) then
    raise exception 'Vous ne pouvez pas saisir de temps sur ce projet : il n''est pas en cours, ou vous n''êtes pas dans son équipe.';
  end if;
  if exists (select 1 from time_tracking.time_entries where timesheet_id = s.id and work_date not between v_week and v_week + 6) then
    raise exception 'Une ligne sort de la semaine.';
  end if;
  if exists (select 1 from time_tracking.time_entries where timesheet_id = s.id group by work_date having sum(hours) > 24) then
    raise exception 'Une journée dépasse 24 heures.';
  end if;
  if exists (select 1 from time_tracking.time_entries where timesheet_id = s.id and work_date > billing.today()) and p_submit then
    raise exception 'Une ligne est dans le futur.';
  end if;
  if p_submit and not exists (select 1 from time_tracking.time_entries where timesheet_id = s.id) then
    raise exception 'Saisissez au moins une ligne.';
  end if;
  update time_tracking.timesheets set status = case when p_submit then 'submitted' else 'draft' end::time_tracking.timesheet_status,
    submitted_at = case when p_submit then now() end where id = s.id;
  if p_submit then perform private.log(p_tenant, p_actor, 'timesheet.submitted', 'timesheet', s.id, jsonb_build_object('week', v_week)); end if;
  return s.id;
end $$;

-- Only the backend runs these functions; the private helpers are for them alone.
revoke all on all functions in schema crm, projects from public, anon, authenticated;
grant usage on schema crm, projects to service_role;
grant execute on all functions in schema crm, projects to service_role;
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace and p.proname in (
    'email_of', 'is_active_member', 'check_customer', 'check_entity', 'customer_choices', 'require_crm_read', 'check_crm_owner', 'opportunity_json', 'activity_json',
    'can_see_activity', 'lock_opportunity', 'in_project', 'can_see_project', 'runs_project', 'open_project', 'project_json', 'run_project') loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
