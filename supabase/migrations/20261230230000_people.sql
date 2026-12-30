-- HR files, leave, timesheets and expenses.
-- These tables were readable by every member of the company. They are now closed to the browser:
-- everything goes through the hr functions below, called by the backend, which decide what the caller may see and do.

revoke all on all tables in schema hr, time_tracking, finance from anon, authenticated;

insert into iam.permissions (code, module, description) values ('hr.time.approve', 'hr', 'Approve timesheets');
insert into iam.role_permissions (role_id, permission_id) select r.id, p.id from iam.roles r, iam.permissions p
  where p.code = 'hr.time.approve' and r.code in ('tenant_admin', 'platform_admin', 'hr_manager', 'manager');

-- An employee belongs to one legal entity.
alter table hr.employees add column entity_id uuid not null,
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id);
create index on hr.employees (tenant_id, entity_id);
create index on hr.employees (manager_id);

alter table hr.leave_types add column tracks_balance boolean not null default true, add column is_active boolean not null default true;
alter table hr.leave_requests
  add column starts_at_noon boolean not null default false, add column ends_at_noon boolean not null default false,
  add column decided_by uuid references auth.users(id) on delete set null, add column decision_comment text not null default '';
alter table time_tracking.timesheets
  add column decided_by uuid references auth.users(id) on delete set null, add column decided_at timestamptz,
  add column decision_comment text not null default '';
alter table finance.expenses
  add column decided_by uuid references auth.users(id) on delete set null, add column decided_at timestamptz,
  add column decision_comment text not null default '', add column reimbursed_at timestamptz;
create unique index one_employee_per_account on hr.employees (tenant_id, user_id) where user_id is not null;

-- Leave credited to an employee. The balance is these movements minus the approved requests.
create table hr.leave_movements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  employee_id uuid not null,
  leave_type_id uuid not null,
  days numeric(6,2) not null check (days <> 0),
  reason text not null check (trim(reason) <> ''),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, employee_id) references hr.employees (tenant_id, id),
  foreign key (tenant_id, leave_type_id) references hr.leave_types (tenant_id, id)
);
revoke all on hr.leave_movements from anon, authenticated;
alter table hr.leave_movements enable row level security;
create index idx_leave_movements on hr.leave_movements (tenant_id, employee_id, leave_type_id);

create function private.create_leave_types() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into hr.leave_types (tenant_id, code, name, is_paid, requires_approval, tracks_balance) values
    (new.id, 'CP', 'Congés payés', true, true, true), (new.id, 'RTT', 'RTT', true, true, true),
    (new.id, 'CSS', 'Congé sans solde', false, true, false), (new.id, 'MAL', 'Arrêt maladie', false, false, false)
  on conflict do nothing;
  return new;
end $$;
revoke all on function private.create_leave_types() from public;
create trigger create_leave_types after insert on platform.tenants for each row execute function private.create_leave_types();
insert into hr.leave_types (tenant_id, code, name, is_paid, requires_approval, tracks_balance)
  select t.id, x.* from platform.tenants t, (values ('CP', 'Congés payés', true, true, true), ('RTT', 'RTT', true, true, true),
    ('CSS', 'Congé sans solde', false, true, false), ('MAL', 'Arrêt maladie', false, false, false)) x
  on conflict do nothing;

-- Who may do what ---------------------------------------------------------------------------

-- The caller is a member of an open company. With a feature, also requires the package to include it.
create function private.require_member(p_tenant uuid, p_actor uuid, p_feature text default null) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
      where m.tenant_id = p_tenant and m.user_id = p_actor and m.status = 'active' and t.status in ('trial', 'active'))
    or (p_feature is not null and not private.tenant_has_feature(p_tenant, p_feature)) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

-- Without an entity: for the settings shared by the whole company.
create function private.require_hr(p_tenant uuid, p_actor uuid, p_entity uuid default null) returns void language plpgsql stable set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'hr.employee.manage', p_entity) or not private.tenant_has_feature(p_tenant, 'hr') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

create function private.employee_of(p_tenant uuid, p_actor uuid) returns uuid language sql stable set search_path = '' as
  $$ select id from hr.employees where tenant_id = p_tenant and user_id = p_actor $$;

create function private.require_employee(p_tenant uuid, p_actor uuid) returns uuid language plpgsql stable set search_path = '' as $$
declare e hr.employees;
begin
  select * into e from hr.employees where tenant_id = p_tenant and user_id = p_actor;
  if e.id is null then raise exception 'Votre compte n''est relié à aucune fiche salarié.'; end if;
  if e.status not in ('active', 'on_leave') then raise exception 'Votre fiche salarié n''est plus active.'; end if;
  return e.id;
end $$;

-- Direct or indirect manager.
create function private.manages(p_tenant uuid, p_actor uuid, p_employee uuid) returns boolean
language sql stable set search_path = '' as $$
  with recursive above as (
    select m.id, m.manager_id, m.user_id from hr.employees e join hr.employees m on m.tenant_id = e.tenant_id and m.id = e.manager_id
    where e.tenant_id = p_tenant and e.id = p_employee
    union
    select m.id, m.manager_id, m.user_id from above a join hr.employees m on m.tenant_id = p_tenant and m.id = a.manager_id
  )
  select exists (select 1 from above where user_id = p_actor)
$$;

-- Those who have the permission in the employee's entity, and the employee's managers.
-- Nobody decides on their own request, except a company administrator who has no manager.
create function private.can_decide(p_tenant uuid, p_actor uuid, p_employee uuid, p_permission text) returns boolean
language sql stable set search_path = '' as $$
  select case when e.user_id = p_actor then e.manager_id is null and private.has_permission(p_tenant, p_actor, 'tenant.manage')
    else private.has_permission(p_tenant, p_actor, p_permission, e.entity_id) or private.manages(p_tenant, p_actor, p_employee) end
  from hr.employees e where e.tenant_id = p_tenant and e.id = p_employee
$$;

create function private.employee_name(e hr.employees) returns text language sql immutable set search_path = '' as
  $$ select e.first_name || ' ' || e.last_name $$;

create function private.check_comment(p_approved boolean, p_comment text) returns void language plpgsql immutable set search_path = '' as $$
begin
  if not p_approved and trim(p_comment) = '' then raise exception 'Indiquez le motif du refus.'; end if;
end $$;

-- Employees ---------------------------------------------------------------------------------

-- The full file is for HR, the employee and their managers. Others with hr.employee.read see a directory.
create function hr.list_employees(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', private.employee_of(p_tenant, p_actor),
    'departments', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) order by name), '[]')
      from core.departments where tenant_id = p_tenant),
    -- Accounts of the company, to link to an employee file.
    'accounts', case when private.has_permission_somewhere(p_tenant, p_actor, 'hr.employee.manage') then (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email) order by u.email), '[]')
      from iam.tenant_memberships m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant and m.status in ('active', 'invited')) else '[]' end,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'entity_id', e.entity_id, 'first_name', e.first_name, 'last_name', e.last_name,
        'email', coalesce(e.email, ''), 'job_title', coalesce(e.job_title, ''), 'department_id', e.department_id, 'department', d.name,
        'manager_id', e.manager_id, 'manager', private.employee_name(m), 'can_manage', x.can_manage)
        || case when x.is_full then jsonb_build_object('employee_number', e.employee_number, 'user_id', e.user_id, 'status', e.status,
          'hire_date', e.hire_date, 'termination_date', e.termination_date, 'weekly_hours', e.weekly_hours) else '{}' end
        order by e.last_name, e.first_name), '[]')
      from hr.employees e left join hr.employees m on m.id = e.manager_id left join core.departments d on d.id = e.department_id
      cross join lateral (select private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id) as can_manage,
        e.user_id is not distinct from p_actor or private.has_permission(p_tenant, p_actor, 'hr.contract.read', e.entity_id)
          or private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id) or private.manages(p_tenant, p_actor, e.id) as is_full) x
      where e.tenant_id = p_tenant and (x.is_full
        or (e.status in ('active', 'on_leave') and private.has_permission(p_tenant, p_actor, 'hr.employee.read', e.entity_id)))));
end $$;

create function hr.save_employee(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r hr.employees; v_id uuid := p_id;
begin
  perform 1 from platform.tenants where id = p_tenant for update;  -- one change of the hierarchy at a time
  r := jsonb_populate_record(null::hr.employees, p_data);
  perform private.require_hr(p_tenant, p_actor, r.entity_id);
  if p_id is not null then
    perform private.require_hr(p_tenant, p_actor, entity_id) from hr.employees where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Salarié introuvable.' using errcode = 'P0002'; end if;
  end if;
  if not exists (select 1 from core.entities where tenant_id = p_tenant and id = r.entity_id) then
    raise exception 'Société introuvable.' using errcode = 'P0002';
  end if;
  if r.user_id is not null and not exists (select 1 from iam.tenant_memberships
      where tenant_id = p_tenant and user_id = r.user_id and status in ('active', 'invited')) then
    raise exception 'Ce compte n''est pas membre de l''entreprise.';
  end if;
  if exists (select 1 from hr.employees where tenant_id = p_tenant and user_id = r.user_id and id is distinct from p_id) then
    raise exception 'Ce compte est déjà relié à une autre fiche.';
  end if;
  if exists (select 1 from hr.employees where tenant_id = p_tenant and employee_number = r.employee_number and id is distinct from p_id) then
    raise exception 'Ce matricule est déjà utilisé.';
  end if;
  if r.termination_date < r.hire_date then raise exception 'La date de départ précède la date d''embauche.'; end if;
  if r.status = 'terminated' and r.termination_date is null then raise exception 'Indiquez la date de départ.'; end if;
  if r.manager_id is not null and not exists (select 1 from hr.employees where tenant_id = p_tenant and id = r.manager_id) then
    raise exception 'Responsable introuvable.' using errcode = 'P0002';
  end if;
  if r.department_id is not null and not exists (select 1 from core.departments where tenant_id = p_tenant and id = r.department_id) then
    raise exception 'Service introuvable.' using errcode = 'P0002';
  end if;
  if p_id is not null and exists (
    with recursive above as (
      select id, manager_id from hr.employees where tenant_id = p_tenant and id = r.manager_id
      union select e.id, e.manager_id from above a join hr.employees e on e.tenant_id = p_tenant and e.id = a.manager_id
    ) select 1 from above where id = p_id) then
    raise exception 'Un salarié ne peut pas être son propre responsable, même indirectement.';
  end if;
  if v_id is null then
    insert into hr.employees (tenant_id, entity_id, employee_number, first_name, last_name) values (p_tenant, r.entity_id, r.employee_number, r.first_name, r.last_name)
    returning id into v_id;
  end if;
  update hr.employees set entity_id = r.entity_id, user_id = r.user_id, employee_number = r.employee_number, first_name = r.first_name, last_name = r.last_name,
    email = r.email, department_id = r.department_id, manager_id = r.manager_id, job_title = r.job_title, status = r.status,
    hire_date = r.hire_date, termination_date = r.termination_date, weekly_hours = r.weekly_hours, updated_at = now()
  where tenant_id = p_tenant and id = v_id;
  perform private.log(p_tenant, p_actor, case when p_id is null then 'employee.created' else 'employee.updated' end, 'employee', v_id,
    jsonb_build_object('name', r.first_name || ' ' || r.last_name));
  return v_id;
end $$;

create function hr.save_department(p_tenant uuid, p_actor uuid, p_id uuid, p_code text, p_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.require_hr(p_tenant, p_actor);
  if exists (select 1 from core.departments where tenant_id = p_tenant and code = p_code and id is distinct from p_id) then
    raise exception 'Ce code est déjà utilisé.';
  end if;
  if p_id is null then
    insert into core.departments (tenant_id, code, name) values (p_tenant, p_code, p_name) returning id into v_id;
  else
    update core.departments set code = p_code, name = p_name where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Service introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'department.saved', 'department', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;

-- Leave -------------------------------------------------------------------------------------

-- The eleven public holidays of metropolitan France (Alsace-Moselle has two more).
create function hr.is_public_holiday(p_day date) returns boolean language plpgsql immutable set search_path = '' as $$
declare y int := extract(year from p_day); a int; b int; c int; d int; e int; h int; l int; m int; easter date;
begin
  if to_char(p_day, 'MM-DD') in ('01-01', '05-01', '05-08', '07-14', '08-15', '11-01', '11-11', '12-25') then return true; end if;
  a := y % 19; b := y / 100; c := y % 100; d := (b - (b + 8) / 25 + 1) / 3;
  h := (19 * a + b - b / 4 - d + 15) % 30;
  l := (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7;
  m := (a + 11 * h + 22 * l) / 451; e := h + l - 7 * m + 114;
  easter := make_date(y, e / 31, e % 31 + 1);
  return p_day - easter in (1, 39, 50);
end $$;

-- Working days (Monday to Friday, public holidays excluded).
create function hr.count_leave_days(p_start date, p_end date, p_starts_at_noon boolean, p_ends_at_noon boolean) returns numeric
language sql immutable set search_path = '' as $$
  select coalesce(sum(1 - case when p_starts_at_noon and d = p_start then 0.5 else 0 end
                       - case when p_ends_at_noon and d = p_end then 0.5 else 0 end), 0)
  from (select g::date as d from generate_series(p_start::timestamp, p_end::timestamp, interval '1 day') g) x
  where extract(isodow from d) < 6 and not hr.is_public_holiday(d)
$$;

create function private.leave_balance(p_tenant uuid, p_employee uuid, p_type uuid, p_statuses hr.leave_status[]) returns numeric
language sql stable set search_path = '' as $$
  select (select coalesce(sum(days), 0) from hr.leave_movements where tenant_id = p_tenant and employee_id = p_employee and leave_type_id = p_type)
    - (select coalesce(sum(requested_days), 0) from hr.leave_requests
       where tenant_id = p_tenant and employee_id = p_employee and leave_type_id = p_type and status = any (p_statuses))
$$;

create function hr.leave_overview(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := private.employee_of(p_tenant, p_actor);
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', v_me, 'can_configure', private.has_permission(p_tenant, p_actor, 'hr.employee.manage'),
    'types', (select coalesce(jsonb_agg(to_jsonb(t) - 'tenant_id' order by t.name), '[]') from hr.leave_types t where tenant_id = p_tenant),
    'balances', (select coalesce(jsonb_agg(jsonb_build_object('employee_id', e.id, 'employee', private.employee_name(e), 'type_id', t.id, 'type', t.name,
        'can_credit', private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id),
        'balance', private.leave_balance(p_tenant, e.id, t.id, '{approved}'),
        'available', private.leave_balance(p_tenant, e.id, t.id, '{approved,submitted}')) order by e.last_name, e.first_name, t.name), '[]')
      from hr.employees e join hr.leave_types t on t.tenant_id = e.tenant_id and t.tracks_balance and t.is_active
      where e.tenant_id = p_tenant and e.status in ('active', 'on_leave') and (e.id = v_me
        or private.can_decide(p_tenant, p_actor, e.id, 'hr.leave.approve') or private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id))),
    'requests', (select coalesce(jsonb_agg(x.j order by x.start_date desc, x.created_at desc), '[]') from (
      select r.start_date, r.created_at, jsonb_build_object('id', r.id, 'employee_id', e.id, 'employee', private.employee_name(e), 'type', t.name,
        'start_date', r.start_date, 'end_date', r.end_date, 'starts_at_noon', r.starts_at_noon, 'ends_at_noon', r.ends_at_noon,
        'days', r.requested_days, 'reason', coalesce(r.reason, ''), 'status', r.status, 'decision_comment', r.decision_comment,
        'can_decide', r.status = 'submitted' and private.can_decide(p_tenant, p_actor, e.id, 'hr.leave.approve'),
        'can_cancel', (e.id = v_me and (r.status = 'submitted' or r.status = 'approved' and r.start_date > billing.today()))
          or (private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id) and e.id is distinct from v_me and r.status in ('submitted', 'approved'))) as j
      from hr.leave_requests r join hr.employees e on e.id = r.employee_id join hr.leave_types t on t.id = r.leave_type_id
      where r.tenant_id = p_tenant and (e.id = v_me or private.can_decide(p_tenant, p_actor, e.id, 'hr.leave.approve')
        or private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id))
      order by r.start_date desc, r.created_at desc limit 500) x));
end $$;

create function hr.save_leave_type(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r hr.leave_types := jsonb_populate_record(null::hr.leave_types, p_data); v_id uuid := p_id;
begin
  perform private.require_hr(p_tenant, p_actor);
  if exists (select 1 from hr.leave_types where tenant_id = p_tenant and code = r.code and id is distinct from p_id) then
    raise exception 'Ce code est déjà utilisé.';
  end if;
  if p_id is null then
    insert into hr.leave_types (tenant_id, code, name, is_paid, requires_approval, tracks_balance, is_active)
    values (p_tenant, r.code, r.name, r.is_paid, r.requires_approval, r.tracks_balance, r.is_active) returning id into v_id;
  else
    update hr.leave_types set code = r.code, name = r.name, is_paid = r.is_paid, requires_approval = r.requires_approval,
      tracks_balance = r.tracks_balance, is_active = r.is_active where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Type de congé introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'leave_type.saved', 'leave_type', v_id, jsonb_build_object('name', r.name));
  return v_id;
end $$;

-- Credits (or corrects) one employee, or every active employee when p_employee is null. Returns the number of employees.
create function hr.credit_leave(p_tenant uuid, p_actor uuid, p_employee uuid, p_type uuid, p_days numeric, p_reason text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_count integer;
begin
  if p_employee is null then perform private.require_hr(p_tenant, p_actor);
  else
    perform private.require_hr(p_tenant, p_actor, entity_id) from hr.employees where tenant_id = p_tenant and id = p_employee;
    if not found then raise exception 'Salarié introuvable.' using errcode = 'P0002'; end if;
  end if;
  if not exists (select 1 from hr.leave_types where tenant_id = p_tenant and id = p_type and tracks_balance) then
    raise exception 'Ce type de congé n''a pas de solde.';
  end if;
  insert into hr.leave_movements (tenant_id, employee_id, leave_type_id, days, reason, created_by)
  select p_tenant, id, p_type, p_days, p_reason, p_actor from hr.employees
  where tenant_id = p_tenant and status in ('active', 'on_leave') and (p_employee is null or id = p_employee);
  get diagnostics v_count = row_count;
  if v_count = 0 then raise exception 'Aucun salarié actif concerné.'; end if;
  perform private.log(p_tenant, p_actor, 'leave.credited', 'leave_type', p_type, jsonb_build_object('days', p_days, 'employees', v_count, 'reason', p_reason));
  return v_count;
end $$;

create function hr.request_leave(p_tenant uuid, p_actor uuid, p_employee uuid, p_type uuid, p_start date, p_end date,
  p_starts_at_noon boolean, p_ends_at_noon boolean, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e hr.employees; t hr.leave_types; v_days numeric; v_available numeric; v_id uuid; v_employee uuid := p_employee;
begin
  perform private.require_member(p_tenant, p_actor, 'hr');
  if v_employee is null or v_employee = private.employee_of(p_tenant, p_actor) then
    v_employee := private.require_employee(p_tenant, p_actor);
  end if;
  select * into e from hr.employees where tenant_id = p_tenant and id = v_employee for update;  -- one request at a time
  if e.id is null then raise exception 'Salarié introuvable.' using errcode = 'P0002'; end if;
  if e.user_id is distinct from p_actor then perform private.require_hr(p_tenant, p_actor, e.entity_id); end if;
  select * into t from hr.leave_types where tenant_id = p_tenant and id = p_type and is_active;
  if t.id is null then raise exception 'Type de congé introuvable.' using errcode = 'P0002'; end if;
  if p_end < p_start then raise exception 'La date de fin précède la date de début.'; end if;
  if p_end > p_start + 366 then raise exception 'La période dépasse un an.'; end if;
  if p_start < e.hire_date or p_end > e.termination_date then raise exception 'La période sort des dates du contrat.'; end if;
  v_days := hr.count_leave_days(p_start, p_end, p_starts_at_noon, p_ends_at_noon);
  if v_days <= 0 then raise exception 'Cette période ne contient aucun jour travaillé.'; end if;
  -- Two half days can share the same date.
  if exists (select 1 from hr.leave_requests r where r.tenant_id = p_tenant and r.employee_id = e.id and r.status in ('submitted', 'approved')
      and (r.start_date + case when r.starts_at_noon then interval '12 hours' else interval '0' end,
           r.end_date + case when r.ends_at_noon then interval '12 hours' else interval '24 hours' end)
        overlaps (p_start + case when p_starts_at_noon then interval '12 hours' else interval '0' end,
           p_end + case when p_ends_at_noon then interval '12 hours' else interval '24 hours' end)) then
    raise exception 'Une autre demande couvre déjà cette période.';
  end if;
  if t.tracks_balance then
    v_available := private.leave_balance(p_tenant, e.id, t.id, '{approved,submitted}');
    if v_days > v_available then
      raise exception 'Solde insuffisant : % jours demandés, % disponibles.', trim_scale(v_days), trim_scale(v_available);
    end if;
  end if;
  insert into hr.leave_requests (tenant_id, employee_id, leave_type_id, start_date, end_date, starts_at_noon, ends_at_noon, requested_days, reason, status)
  values (p_tenant, e.id, t.id, p_start, p_end, p_starts_at_noon, p_ends_at_noon, v_days, p_reason,
    case when t.requires_approval then 'submitted' else 'approved' end::hr.leave_status) returning id into v_id;
  perform private.log(p_tenant, p_actor, 'leave.requested', 'leave_request', v_id, jsonb_build_object('name', private.employee_name(e), 'days', v_days));
  return v_id;
end $$;

create function hr.decide_leave(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean, p_comment text) returns void
language plpgsql security definer set search_path = '' as $$
declare r hr.leave_requests;
begin
  perform private.require_member(p_tenant, p_actor, 'hr');
  select * into r from hr.leave_requests where tenant_id = p_tenant and id = p_id for update;
  if r.id is null then raise exception 'Demande introuvable.' using errcode = 'P0002'; end if;
  if not private.can_decide(p_tenant, p_actor, r.employee_id, 'hr.leave.approve') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if r.status <> 'submitted' then raise exception 'Cette demande n''est plus en attente.'; end if;
  perform private.check_comment(p_approved, p_comment);
  update hr.leave_requests set status = case when p_approved then 'approved' else 'rejected' end::hr.leave_status, decided_at = now(),
    decided_by = p_actor, approver_employee_id = private.employee_of(p_tenant, p_actor), decision_comment = p_comment where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_approved then 'leave.approved' else 'leave.rejected' end, 'leave_request', p_id,
    jsonb_build_object('name', (select private.employee_name(e) from hr.employees e where id = r.employee_id), 'days', r.requested_days));
end $$;

create function hr.cancel_leave(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare r hr.leave_requests; v_own boolean;
begin
  perform private.require_member(p_tenant, p_actor, 'hr');
  select * into r from hr.leave_requests where tenant_id = p_tenant and id = p_id for update;
  v_own := r.employee_id = private.employee_of(p_tenant, p_actor);
  if r.id is null or not (coalesce(v_own, false) or private.has_permission(p_tenant, p_actor, 'hr.employee.manage',
      (select entity_id from hr.employees where id = r.employee_id))) then
    raise exception 'Demande introuvable.' using errcode = 'P0002';
  end if;
  if r.status not in ('submitted', 'approved') then raise exception 'Cette demande ne peut plus être annulée.'; end if;
  if v_own and r.status = 'approved' and r.start_date <= billing.today() then
    raise exception 'Ce congé a commencé : demandez son annulation à votre responsable RH.';
  end if;
  update hr.leave_requests set status = 'cancelled' where id = p_id;
  perform private.log(p_tenant, p_actor, 'leave.cancelled', 'leave_request', p_id,
    jsonb_build_object('name', (select private.employee_name(e) from hr.employees e where id = r.employee_id), 'days', r.requested_days));
end $$;

-- Timesheets, one per employee and week -------------------------------------------------------

create function private.timesheet_json(s time_tracking.timesheets) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', s.id, 'employee', private.employee_name(e), 'week', s.period_start, 'status', s.status,
    'decision_comment', s.decision_comment, 'weekly_hours', e.weekly_hours,
    'total', (select coalesce(sum(hours), 0) from time_tracking.time_entries where timesheet_id = s.id),
    'entries', (select coalesce(jsonb_agg(jsonb_build_object('work_date', work_date, 'hours', hours, 'description', coalesce(description, ''))
      order by work_date, created_at), '[]') from time_tracking.time_entries where timesheet_id = s.id))
  from hr.employees e where e.id = s.employee_id
$$;

create function hr.time_overview(p_tenant uuid, p_actor uuid, p_week date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := private.employee_of(p_tenant, p_actor);
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', v_me,
    'weekly_hours', (select weekly_hours from hr.employees where id = v_me),
    'sheet', (select private.timesheet_json(s) from time_tracking.timesheets s where s.employee_id = v_me and s.period_start = date_trunc('week', p_week)::date),
    'to_decide', (select coalesce(jsonb_agg(private.timesheet_json(s) order by s.period_start), '[]') from time_tracking.timesheets s
      where s.tenant_id = p_tenant and s.status = 'submitted'
        and private.can_decide(p_tenant, p_actor, s.employee_id, 'hr.time.approve')));
end $$;

create function hr.save_timesheet(p_tenant uuid, p_actor uuid, p_week date, p_entries jsonb, p_submit boolean) returns uuid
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
  insert into time_tracking.time_entries (tenant_id, timesheet_id, work_date, hours, description)
  select p_tenant, s.id, (x ->> 'work_date')::date, (x ->> 'hours')::numeric, x ->> 'description' from jsonb_array_elements(p_entries) x;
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

create function hr.decide_timesheet(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean, p_comment text) returns void
language plpgsql security definer set search_path = '' as $$
declare s time_tracking.timesheets;
begin
  perform private.require_member(p_tenant, p_actor, 'time_tracking');
  select * into s from time_tracking.timesheets where tenant_id = p_tenant and id = p_id for update;
  if s.id is null then raise exception 'Feuille de temps introuvable.' using errcode = 'P0002'; end if;
  if not private.can_decide(p_tenant, p_actor, s.employee_id, 'hr.time.approve') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if s.status <> 'submitted' then raise exception 'Cette feuille de temps n''est plus en attente.'; end if;
  perform private.check_comment(p_approved, p_comment);
  update time_tracking.timesheets set status = case when p_approved then 'approved' else 'rejected' end::time_tracking.timesheet_status,
    decided_at = now(), decided_by = p_actor, approved_by = case when p_approved then private.employee_of(p_tenant, p_actor) end,
    decision_comment = p_comment where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_approved then 'timesheet.approved' else 'timesheet.rejected' end, 'timesheet', p_id,
    jsonb_build_object('name', (select private.employee_name(e) from hr.employees e where id = s.employee_id), 'week', s.period_start));
end $$;

-- Expenses ------------------------------------------------------------------------------------

create function private.can_see_expense(p_tenant uuid, p_actor uuid, x finance.expenses) returns boolean language sql stable set search_path = '' as $$
  select x.employee_id is not distinct from private.employee_of(p_tenant, p_actor)
    or (x.status <> 'draft' and private.can_decide(p_tenant, p_actor, x.employee_id, 'finance.manage'))
$$;

create function hr.expense_overview(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := private.employee_of(p_tenant, p_actor);
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', v_me, 'items', (select coalesce(jsonb_agg(x.j order by x.expense_date desc, x.created_at desc), '[]') from (
    select x.expense_date, x.created_at, jsonb_build_object('id', x.id, 'employee', private.employee_name(e), 'own', e.id is not distinct from v_me,
      'expense_date', x.expense_date, 'category', x.category, 'description', x.description, 'amount', x.amount, 'status', x.status,
      'decision_comment', x.decision_comment, 'receipt', (select file_name from documents.records where id = x.receipt_document_id and current_version > 0),
      'can_decide', x.status = 'submitted' and private.can_decide(p_tenant, p_actor, e.id, 'finance.manage'),
      'can_reimburse', x.status = 'approved' and private.has_permission(p_tenant, p_actor, 'finance.manage', e.entity_id)) as j
    from finance.expenses x join hr.employees e on e.id = x.employee_id
    where x.tenant_id = p_tenant and private.can_see_expense(p_tenant, p_actor, x)
    order by x.expense_date desc, x.created_at desc limit 500) x));
end $$;

create function hr.save_expense(p_tenant uuid, p_actor uuid, p_id uuid, p_date date, p_category text, p_description text, p_amount numeric, p_submit boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_me uuid; v_id uuid := p_id; v_status text;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  v_me := private.require_employee(p_tenant, p_actor);
  if p_date > billing.today() then raise exception 'La date de la dépense est dans le futur.'; end if;
  if p_id is null then
    insert into finance.expenses (tenant_id, employee_id, expense_date, category, description, amount, status)
    values (p_tenant, v_me, p_date, p_category, p_description, p_amount, 'draft') returning id into v_id;
  else
    select status into v_status from finance.expenses where tenant_id = p_tenant and employee_id = v_me and id = p_id for update;
    if v_status is null then raise exception 'Dépense introuvable.' using errcode = 'P0002'; end if;
    if v_status not in ('draft', 'rejected') then raise exception 'Cette dépense est déjà envoyée.'; end if;
  end if;
  update finance.expenses set expense_date = p_date, category = p_category, description = p_description, amount = p_amount,
    status = case when p_submit then 'submitted' else 'draft' end where id = v_id;
  if p_submit then perform private.log(p_tenant, p_actor, 'expense.submitted', 'expense', v_id, jsonb_build_object('amount', p_amount)); end if;
  return v_id;
end $$;

create function hr.delete_expense(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_receipt uuid;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  delete from finance.expenses where tenant_id = p_tenant and id = p_id and employee_id = private.employee_of(p_tenant, p_actor) and status = 'draft'
    returning receipt_document_id into v_receipt;
  if not found then raise exception 'Seul votre propre brouillon peut être supprimé.'; end if;
  update documents.records set status = 'archived', updated_at = now() where id = v_receipt;
end $$;

create function hr.decide_expense(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean, p_comment text) returns void
language plpgsql security definer set search_path = '' as $$
declare x finance.expenses;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  select * into x from finance.expenses where tenant_id = p_tenant and id = p_id for update;
  if x.id is null then raise exception 'Dépense introuvable.' using errcode = 'P0002'; end if;
  if not private.can_decide(p_tenant, p_actor, x.employee_id, 'finance.manage') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if x.status <> 'submitted' then raise exception 'Cette dépense n''est plus en attente.'; end if;
  perform private.check_comment(p_approved, p_comment);
  update finance.expenses set status = case when p_approved then 'approved' else 'rejected' end, decided_at = now(), decided_by = p_actor,
    approved_by = case when p_approved then private.employee_of(p_tenant, p_actor) end, decision_comment = p_comment where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_approved then 'expense.approved' else 'expense.rejected' end, 'expense', p_id,
    jsonb_build_object('name', (select private.employee_name(e) from hr.employees e where id = x.employee_id), 'amount', x.amount));
end $$;

create function hr.reimburse_expense(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare x finance.expenses;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  if not private.has_permission(p_tenant, p_actor, 'finance.manage', (select e.entity_id from finance.expenses y join hr.employees e on e.id = y.employee_id
      where y.tenant_id = p_tenant and y.id = p_id)) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  update finance.expenses set status = 'reimbursed', reimbursed_at = now()
  where tenant_id = p_tenant and id = p_id and status = 'approved' returning * into x;
  if x.id is null then raise exception 'Seule une dépense acceptée peut être remboursée.'; end if;
  perform private.log(p_tenant, p_actor, 'expense.reimbursed', 'expense', p_id,
    jsonb_build_object('name', (select private.employee_name(e) from hr.employees e where id = x.employee_id), 'amount', x.amount));
end $$;

-- Receipts are kept by the document service, in the finance documents of the employee's entity.
-- An employee has no right on finance documents: the expense gives access to its receipt.
create function hr.begin_receipt(p_tenant uuid, p_actor uuid, p_id uuid, p_file_name text, p_mime_type text, p_extension text,
  p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare x finance.expenses; d documents.records; e hr.employees;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  select * into e from hr.employees where id = private.require_employee(p_tenant, p_actor);
  select * into x from finance.expenses where tenant_id = p_tenant and id = p_id and employee_id = e.id for update;
  if x.id is null then raise exception 'Dépense introuvable.' using errcode = 'P0002'; end if;
  if x.status not in ('draft', 'rejected') then raise exception 'Cette dépense est déjà envoyée.'; end if;
  if x.receipt_document_id is null then
    d := private.new_document(p_tenant, p_actor, e.entity_id, 'FINANCE', 'Justificatif : ' || x.description, 'confidential', p_file_name);
    update finance.expenses set receipt_document_id = d.id where id = x.id;
  else
    select * into d from documents.records where id = x.receipt_document_id for update;
  end if;
  return private.reserve_version(d, p_actor, p_file_name, p_mime_type, p_extension, p_file_size, p_checksum, p_provider);
end $$;

create function hr.open_receipt(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare x finance.expenses; d documents.records;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into x from finance.expenses where tenant_id = p_tenant and id = p_id;
  if x.id is null or not private.can_see_expense(p_tenant, p_actor, x) then raise exception 'Dépense introuvable.' using errcode = 'P0002'; end if;
  select * into d from documents.records where id = x.receipt_document_id;
  return private.open_document(p_actor, d, null);
end $$;

-- Only the backend runs these functions; the private helpers are for them alone.
revoke all on all functions in schema hr from public, anon, authenticated;
grant usage on schema hr to service_role;
grant execute on all functions in schema hr to service_role;
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace and p.proname in (
    'require_member', 'require_hr', 'can_see_expense', 'employee_of', 'require_employee', 'manages', 'can_decide', 'employee_name',
    'check_comment', 'leave_balance', 'timesheet_json') loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
