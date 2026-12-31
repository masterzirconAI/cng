-- Approval circuits. A company decides who must approve what, from which amount, and in which order.
--
-- Without a circuit, each module keeps its usual rule. With one, the decision is taken here, step by step,
-- and the module only receives the result. A request keeps a copy of its steps: changing a circuit
-- only affects what is sent afterwards. Nobody approves their own request.

-- The first tables were a draft that nothing uses. They go only if they are empty.
do $$ declare t text; v_used boolean; begin
  foreach t in array array['definitions', 'instances', 'tasks', 'steps', 'transitions', 'approval_requests'] loop
    execute format('select exists (select 1 from workflow.%I)', t) into v_used;
    if v_used then raise exception 'workflow.% contains data: nothing was changed', t; end if;
  end loop;
end $$;
drop table workflow.approval_requests, workflow.transitions, workflow.steps, workflow.tasks, workflow.instances, workflow.definitions;
drop type workflow.instance_status;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('workflow.reminder_days', 'tenant', 'Validations', 1, 'Relancer les valideurs après (jours)', 'Puis au même rythme, tant que la demande attend.', 'integer', '2', 1, 60);

create table workflow.circuits (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  name text not null,
  subject text not null check (subject in ('purchase_order', 'supplier_invoice', 'expense', 'leave')),
  entity_id uuid,                                                            -- null: all of them
  minimum numeric(14,2) not null default 0 check (minimum >= 0),             -- euros, or days for a leave
  steps jsonb not null check (jsonb_typeof(steps) = 'array' and jsonb_array_length(steps) between 1 and 10),
  is_active boolean not null default true,
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id)
);
create index idx_circuits_tenant on workflow.circuits (tenant_id, subject);
create index idx_circuits_entity on workflow.circuits (tenant_id, entity_id);

create table workflow.requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  circuit_id uuid references workflow.circuits(id) on delete set null,
  circuit_name text not null,
  subject text not null,
  subject_id uuid not null,
  entity_id uuid not null,
  author_id uuid references auth.users(id) on delete set null,
  title text not null,
  detail text not null,
  steps jsonb not null,
  step integer not null default 1,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  created_at timestamptz not null default now(),
  step_since timestamptz not null default now(),
  closed_at timestamptz
);
create unique index idx_requests_pending on workflow.requests (subject, subject_id) where status = 'pending';
create index idx_requests_tenant on workflow.requests (tenant_id, status);
create index idx_requests_circuit on workflow.requests (circuit_id);
create index idx_requests_author on workflow.requests (author_id);

create table workflow.decisions (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  request_id uuid not null references workflow.requests(id) on delete cascade,
  step integer not null,
  step_name text not null,
  user_id uuid references auth.users(id) on delete set null,
  approved boolean not null,
  comment text not null default '',
  created_at timestamptz not null default now()
);
create index idx_decisions_request on workflow.decisions (request_id);
create index idx_decisions_tenant on workflow.decisions (tenant_id);
create index idx_decisions_user on workflow.decisions (user_id);

create function private.in_circuit(p_subject text, p_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from workflow.requests where subject = p_subject and subject_id = p_id and status = 'pending')
$$;

-- Who can decide now. If the step has nobody (no manager, empty role, or only the author), the administrators decide.
create function private.circuit_approvers(r workflow.requests) returns setof uuid language plpgsql stable security definer set search_path = '' as $$
declare s jsonb := r.steps -> (r.step - 1);
begin
  return query
    with recursive above as (
      select m.id, m.manager_id, m.user_id, 1 as level from hr.employees e join hr.employees m on m.tenant_id = e.tenant_id and m.id = e.manager_id
        where e.tenant_id = r.tenant_id and e.user_id = r.author_id
      union all
      select m.id, m.manager_id, m.user_id, a.level + 1 from above a join hr.employees m on m.tenant_id = r.tenant_id and m.id = a.manager_id where a.level < 20
    ), chosen as (
      -- The nearest manager who has an account.
      (select a.user_id from above a where s ->> 'kind' = 'manager' and a.user_id <> r.author_id and private.is_active_member(r.tenant_id, a.user_id) order by a.level limit 1)
      union select (s ->> 'user_id')::uuid where s ->> 'kind' = 'person'
      union select m.user_id from iam.tenant_memberships m join iam.member_roles mr on mr.membership_id = m.id
        where s ->> 'kind' = 'role' and m.tenant_id = r.tenant_id and mr.role_id = (s ->> 'role_id')::uuid and (mr.entity_id is null or mr.entity_id = r.entity_id)
    ) select c.user_id from chosen c where c.user_id is distinct from r.author_id and private.is_active_member(r.tenant_id, c.user_id) and not private.is_api_key(c.user_id);
  if found then return; end if;
  return query select m.user_id from iam.tenant_memberships m where m.tenant_id = r.tenant_id and m.status = 'active' and m.user_id is distinct from r.author_id
    and not private.is_api_key(m.user_id) and private.has_permission(r.tenant_id, m.user_id, 'tenant.manage');
  if found then return; end if;
  -- A company with a single administrator: the usual rule of the modules.
  return query select r.author_id where private.has_permission(r.tenant_id, r.author_id, 'tenant.manage');
end $$;

create function private.notify_circuit(r workflow.requests, p_title text) returns void language sql security definer set search_path = '' as $$
  select private.notify(r.tenant_id, u, 'approvals', p_title || r.title, r.detail, null, r.id) from private.circuit_approvers(r) u
$$;

-- Starts the most precise circuit: the one of the entity first, then the highest minimum.
create function private.start_circuit(p_tenant uuid, p_subject text, p_id uuid, p_entity uuid, p_value numeric, p_author uuid, p_title text, p_detail text) returns void
language plpgsql security definer set search_path = '' as $$
declare c workflow.circuits; r workflow.requests;
begin
  update workflow.requests set status = 'cancelled', closed_at = now() where subject = p_subject and subject_id = p_id and status = 'pending';
  if not private.tenant_has_feature(p_tenant, 'workflows') then return; end if;
  select * into c from workflow.circuits where tenant_id = p_tenant and subject = p_subject and is_active and minimum <= p_value and (entity_id is null or entity_id = p_entity)
    order by entity_id is null, minimum desc, id limit 1;
  if c.id is null then return; end if;
  insert into workflow.requests (tenant_id, circuit_id, circuit_name, subject, subject_id, entity_id, author_id, title, detail, steps)
  values (p_tenant, c.id, c.name, p_subject, p_id, p_entity, p_author, p_title, p_detail, c.steps) returning * into r;
  perform private.notify_circuit(r, 'À valider : ');
end $$;

create function private.euros(p numeric) returns text language sql immutable set search_path = '' as $$ select replace(to_char(p, 'FM999999999990.00'), '.', ',') || ' €' $$;

-- The name sorts before `notify`: the circuit exists when the usual notifications are decided.
create function private.circuit_on_purchase_order() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'submitted' and (tg_op = 'INSERT' or old.status <> 'submitted') then
    perform private.start_circuit(new.tenant_id, 'purchase_order', new.id, new.entity_id, new.total_ht, new.created_by, 'Commande ' || new.order_number,
      (select legal_name from procurement.suppliers where id = new.supplier_id) || ', ' || private.euros(new.total_ht) || ' HT'
      || coalesce(E'\n' || (select string_agg(trim(to_char(quantity, 'FM999999990.###'), '.') || ' ' || unit || ' : ' || description, E'\n' order by position)
        from (select * from procurement.purchase_order_lines where purchase_order_id = new.id order by position limit 20) l), ''));
  elsif new.status <> 'submitted' then
    update workflow.requests set status = 'cancelled', closed_at = now() where subject = 'purchase_order' and subject_id = new.id and status = 'pending';
  end if;
  return null;
end $$;
create trigger circuit after insert or update of status on procurement.purchase_orders for each row execute function private.circuit_on_purchase_order();

-- An invoice can be corrected while it waits: the circuit starts again. The author is written just after the insertion.
create function private.circuit_on_supplier_invoice() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'received' then
    if new.created_by is not null and (old.status <> 'received' or (old.created_by, old.total_ht, old.total, old.supplier_id, old.entity_id, old.supplier_invoice_number, old.document_id)
        is distinct from (new.created_by, new.total_ht, new.total, new.supplier_id, new.entity_id, new.supplier_invoice_number, new.document_id)) then
      perform private.start_circuit(new.tenant_id, 'supplier_invoice', new.id, new.entity_id, new.total_ht, new.created_by, 'Facture ' || new.supplier_invoice_number,
        (select legal_name from procurement.suppliers where id = new.supplier_id) || ', ' || private.euros(new.total_ht) || ' HT, ' || private.euros(new.total) || ' TTC');
    end if;
  else
    update workflow.requests set status = 'cancelled', closed_at = now() where subject = 'supplier_invoice' and subject_id = new.id and status = 'pending';
  end if;
  return null;
end $$;
create trigger circuit after update on procurement.supplier_invoices for each row execute function private.circuit_on_supplier_invoice();

create function private.circuit_on_expense() returns trigger language plpgsql security definer set search_path = '' as $$
declare e hr.employees;
begin
  if new.status = 'submitted' and (tg_op = 'INSERT' or old.status <> 'submitted') then
    select * into e from hr.employees where id = new.employee_id;
    perform private.start_circuit(new.tenant_id, 'expense', new.id, e.entity_id, new.amount, e.user_id, 'Note de frais de ' || private.employee_name(e),
      new.description || ', ' || private.euros(new.amount) || ' le ' || private.day(new.expense_date));
  elsif new.status <> 'submitted' then
    update workflow.requests set status = 'cancelled', closed_at = now() where subject = 'expense' and subject_id = new.id and status = 'pending';
  end if;
  return null;
end $$;
create trigger circuit after insert or update of status on finance.expenses for each row execute function private.circuit_on_expense();

create function private.circuit_on_leave() returns trigger language plpgsql security definer set search_path = '' as $$
declare e hr.employees;
begin
  if new.status = 'submitted' and (tg_op = 'INSERT' or old.status <> 'submitted') then
    select * into e from hr.employees where id = new.employee_id;
    perform private.start_circuit(new.tenant_id, 'leave', new.id, e.entity_id, new.requested_days, e.user_id, 'Congé de ' || private.employee_name(e),
      'Du ' || private.day(new.start_date) || ' au ' || private.day(new.end_date) || ', ' || replace(trim(to_char(new.requested_days, 'FM9990.##'), '.'), '.', ',') || ' jour(s)');
  elsif new.status <> 'submitted' then
    update workflow.requests set status = 'cancelled', closed_at = now() where subject = 'leave' and subject_id = new.id and status = 'pending';
  end if;
  return null;
end $$;
create trigger circuit after insert or update of status on hr.leave_requests for each row execute function private.circuit_on_leave();

-- The modules step aside while a circuit runs. Each function is changed in place: a text that is not found stops the migration.
create function private.patch_function(p_function regprocedure, p_from text, p_to text) returns void language plpgsql set search_path = '' as $$
declare v text := pg_get_functiondef(p_function);
begin
  if (length(v) - length(replace(v, p_from, ''))) / length(p_from) <> 1 then raise exception '% : "%" must be found once', p_function, p_from; end if;
  execute replace(v, p_from, p_to);
end $$;
do $$
declare v_refusal text := ' then raise exception ''La décision se prend dans Validations : cette demande suit un circuit.''; end if;' || E'\n  perform private.check_comment(p_approved, p_comment);';
  x record;
begin
  for x in select * from (values
    ('procurement.decide_order(uuid,uuid,uuid,boolean,text)', 'purchase_order'), ('procurement.decide_invoice(uuid,uuid,uuid,boolean,text)', 'supplier_invoice'),
    ('hr.decide_expense(uuid,uuid,uuid,boolean,text)', 'expense'), ('hr.decide_leave(uuid,uuid,uuid,boolean,text)', 'leave')) t(f, s) loop
    perform private.patch_function(x.f::regprocedure, 'perform private.check_comment(p_approved, p_comment);', format('if private.in_circuit(%L, p_id)', x.s) || v_refusal);
  end loop;
  for x in select * from (values
    ('private.on_leave_request()', 'if new.status = ''submitted'' then', 'leave'), ('private.on_expense()', 'if new.status = ''submitted'' then', 'expense'),
    ('private.on_purchase_order()', 'if new.status = ''submitted'' then', 'purchase_order')) t(f, a, s) loop
    perform private.patch_function(x.f::regprocedure, x.a, format('if new.status = ''submitted'' and private.in_circuit(%L, new.id) then null;', x.s) || E'\n  elsif new.status = ''submitted'' then');
  end loop;
  perform private.patch_function('private.on_supplier_invoice()'::regprocedure, 'if new.status = ''received'' and', 'if not private.in_circuit(''supplier_invoice'', new.id) and new.status = ''received'' and');
  -- The button of the module disappears for the same reason.
  for x in select p.oid::regprocedure as f, t.a, t.s from (values
    ('o.status = ''submitted'' and private.can_approve_purchase(', 'purchase_order', 'o'), ('i.status = ''received'' and private.can_approve_purchase(', 'supplier_invoice', 'i'),
    ('x.status = ''submitted'' and private.can_decide(', 'expense', 'x'), ('r.status = ''submitted'' and private.can_decide(', 'leave', 'r')) t(a, s, v)
    join pg_proc p on p.prokind = 'f' and p.pronamespace in ('hr'::regnamespace, 'procurement'::regnamespace) and position(t.a in p.prosrc) > 0 loop
    perform private.patch_function(x.f, x.a, format('not private.in_circuit(%L, %s.id) and ', x.s, left(x.a, 1)) || x.a);
  end loop;
end $$;
drop function private.patch_function(regprocedure, text, text);

-- Configuration --------------------------------------------------------------------------------

create function workflow.list_circuits(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  if not private.has_permission(p_tenant, p_actor, 'workflow.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object('licensed', private.tenant_has_feature(p_tenant, 'workflows'),
    'circuits', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'subject', c.subject, 'entity_id', c.entity_id, 'minimum', c.minimum, 'is_active', c.is_active, 'steps', c.steps,
      'pending', (select count(*) from workflow.requests r where r.circuit_id = c.id and r.status = 'pending')) order by c.subject, c.minimum, c.name), '[]') from workflow.circuits c where c.tenant_id = p_tenant),
    'roles', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'code', code) order by name), '[]') from iam.roles where (tenant_id is null or tenant_id = p_tenant) and code <> 'platform_admin'),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'email', private.email_of(m.user_id)) order by private.email_of(m.user_id)), '[]') from iam.tenant_memberships m
      where m.tenant_id = p_tenant and m.status = 'active' and not private.is_api_key(m.user_id)),
    'entities', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by name), '[]') from core.entities where tenant_id = p_tenant));
end $$;

create function workflow.save_circuit(p_tenant uuid, p_actor uuid, p_id uuid, p_name text, p_subject text, p_entity uuid, p_minimum numeric, p_steps jsonb, p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; s jsonb;
begin
  perform private.require_right(p_tenant, p_actor, 'workflow.manage', 'workflows');
  if p_entity is not null and not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity) then raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  for s in select * from jsonb_array_elements(p_steps) loop
    if s ->> 'kind' = 'role' and not exists (select 1 from iam.roles where id = (s ->> 'role_id')::uuid and (tenant_id is null or tenant_id = p_tenant)) then raise exception 'Choisissez le rôle de l''étape « % ».', s ->> 'name'; end if;
    if s ->> 'kind' = 'person' and not coalesce(private.is_active_member(p_tenant, (s ->> 'user_id')::uuid), false) then raise exception 'Choisissez la personne de l''étape « % ».', s ->> 'name'; end if;
  end loop;
  if p_id is null then
    insert into workflow.circuits (tenant_id, name, subject, entity_id, minimum, steps, is_active) values (p_tenant, p_name, p_subject, p_entity, p_minimum, p_steps, p_is_active) returning id into v_id;
  else
    update workflow.circuits set name = p_name, subject = p_subject, entity_id = p_entity, minimum = p_minimum, steps = p_steps, is_active = p_is_active where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Circuit introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'circuit.saved', 'circuit', v_id, jsonb_build_object('name', p_name, 'minimum', p_minimum, 'steps', p_steps, 'is_active', p_is_active));
  return v_id;
end $$;

create function workflow.delete_circuit(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform private.require_member(p_tenant, p_actor);
  if not private.has_permission(p_tenant, p_actor, 'workflow.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  delete from workflow.circuits where tenant_id = p_tenant and id = p_id returning name into v_name;
  if v_name is null then raise exception 'Circuit introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'circuit.deleted', 'circuit', p_id, jsonb_build_object('name', v_name));
end $$;

-- Requests ---------------------------------------------------------------------------------------

create function private.request_json(r workflow.requests, p_actor uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'title', r.title, 'detail', r.detail, 'subject', r.subject, 'circuit', r.circuit_name, 'author', private.email_of(r.author_id), 'status', r.status, 'created_at', r.created_at,
    'step', r.step, 'steps', (select jsonb_agg(s ->> 'name' order by n) from jsonb_array_elements(r.steps) with ordinality x(s, n)),
    'can_decide', r.status = 'pending' and p_actor in (select private.circuit_approvers(r)),
    'waiting_for', case when r.status = 'pending' then (select jsonb_agg(private.email_of(u)) from private.circuit_approvers(r) u) end,
    'decisions', (select coalesce(jsonb_agg(jsonb_build_object('step', d.step_name, 'person', private.email_of(d.user_id), 'approved', d.approved, 'comment', d.comment, 'at', d.created_at) order by d.id), '[]')
      from workflow.decisions d where d.request_id = r.id))
$$;

-- What waits for the caller, what they sent, and what they decided. Whoever manages the circuits sees all that waits.
create function workflow.overview(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_all boolean := private.has_permission(p_tenant, p_actor, 'workflow.manage');
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('manages', v_all,
    'waiting', (select coalesce(jsonb_agg(private.request_json(r, p_actor) order by r.step_since), '[]') from workflow.requests r
      where r.tenant_id = p_tenant and r.status = 'pending' and p_actor in (select private.circuit_approvers(r))),
    'others', case when v_all then (select coalesce(jsonb_agg(private.request_json(r, p_actor) order by r.step_since), '[]') from (select * from workflow.requests q
      where q.tenant_id = p_tenant and q.status = 'pending' and q.author_id is distinct from p_actor and p_actor not in (select private.circuit_approvers(q)) order by q.step_since limit 100) r) else '[]' end,
    'mine', (select coalesce(jsonb_agg(private.request_json(r, p_actor) order by r.created_at desc), '[]') from (select * from workflow.requests where tenant_id = p_tenant and author_id = p_actor order by created_at desc limit 50) r),
    'decided', (select coalesce(jsonb_agg(private.request_json(r, p_actor) order by r.created_at desc), '[]') from (select * from workflow.requests q where q.tenant_id = p_tenant
      and exists (select 1 from workflow.decisions d where d.request_id = q.id and d.user_id = p_actor) order by q.created_at desc limit 50) r));
end $$;

-- The last approval, or any refusal, gives the result to the module.
create function workflow.decide(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean, p_comment text) returns text language plpgsql security definer set search_path = '' as $$
declare r workflow.requests; v_status text; v_me uuid := private.employee_of(p_tenant, p_actor); v_subject uuid; v_kind text;
begin
  perform private.require_member(p_tenant, p_actor);
  -- The module's row is locked first, as everywhere else.
  select subject, subject_id into v_kind, v_subject from workflow.requests where tenant_id = p_tenant and id = p_id;
  case v_kind when 'purchase_order' then perform 1 from procurement.purchase_orders where id = v_subject for update;
    when 'supplier_invoice' then perform 1 from procurement.supplier_invoices where id = v_subject for update;
    when 'expense' then perform 1 from finance.expenses where id = v_subject for update;
    when 'leave' then perform 1 from hr.leave_requests where id = v_subject for update;
    else raise exception 'Demande introuvable.' using errcode = 'P0002'; end case;
  select * into r from workflow.requests where id = p_id for update;
  if not exists (select 1 from private.circuit_approvers(r) u where u = p_actor) then
    if r.author_id is distinct from p_actor and not exists (select 1 from workflow.decisions where request_id = r.id and user_id = p_actor) and not private.has_permission(p_tenant, p_actor, 'workflow.manage') then
      raise exception 'Demande introuvable.' using errcode = 'P0002';
    end if;
    if r.status = 'pending' then raise exception 'Cette étape attend une autre personne.'; end if;
  end if;
  if r.status <> 'pending' then raise exception 'Cette demande n''est plus en attente.'; end if;
  perform private.check_comment(p_approved, p_comment);
  insert into workflow.decisions (tenant_id, request_id, step, step_name, user_id, approved, comment) values (p_tenant, r.id, r.step, r.steps -> (r.step - 1) ->> 'name', p_actor, p_approved, p_comment);
  perform private.log(p_tenant, p_actor, case when p_approved then 'approval.approved' else 'approval.rejected' end, r.subject, r.subject_id, jsonb_build_object('name', r.title, 'step', r.steps -> (r.step - 1) ->> 'name'));
  if p_approved and r.step < jsonb_array_length(r.steps) then
    update workflow.requests set step = step + 1, step_since = now() where id = r.id returning * into r;
    perform private.notify_circuit(r, 'À valider : ');
    return 'pending';
  end if;
  v_status := case when p_approved then 'approved' else 'rejected' end;
  update workflow.requests set status = v_status, closed_at = now() where id = r.id;
  case r.subject
    when 'purchase_order' then update procurement.purchase_orders set status = v_status, decided_by = p_actor, decided_at = now(), decision_comment = p_comment where id = r.subject_id;
    when 'supplier_invoice' then update procurement.supplier_invoices set status = v_status, decided_by = p_actor, decided_at = now(), decision_comment = p_comment where id = r.subject_id;
    when 'expense' then update finance.expenses set status = v_status, decided_by = p_actor, decided_at = now(), decision_comment = p_comment, approved_by = case when p_approved then v_me end where id = r.subject_id;
    when 'leave' then update hr.leave_requests set status = v_status::hr.leave_status, decided_by = p_actor, decided_at = now(), decision_comment = p_comment, approver_employee_id = v_me where id = r.subject_id;
  end case;
  return v_status;
end $$;

-- Every hour, from the worker.
create function workflow.run_reminders() returns void language sql security definer set search_path = '' as $$
  select private.notify(r.tenant_id, u, 'approvals', 'Toujours à valider : ' || r.title, r.detail, 'circuit:' || r.id || ':' || r.step || ':' || x.times, r.id)
  from workflow.requests r cross join lateral (select floor(extract(epoch from now() - r.step_since) / 86400 / private.setting_number(r.tenant_id, 'workflow.reminder_days'))::int as times) x
    cross join lateral private.circuit_approvers(r) u
  where r.status = 'pending' and x.times >= 1
$$;

do $$ declare t text; f regprocedure; begin
  foreach t in array array['circuits', 'requests', 'decisions'] loop
    execute format('alter table workflow.%I enable row level security', t);
    execute format('revoke all on workflow.%I from anon, authenticated', t);
  end loop;
  grant usage on schema workflow to service_role;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'workflow'::regnamespace loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace and proname in ('in_circuit', 'circuit_approvers', 'notify_circuit', 'start_circuit', 'euros', 'request_json',
      'circuit_on_purchase_order', 'circuit_on_supplier_invoice', 'circuit_on_expense', 'circuit_on_leave') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
