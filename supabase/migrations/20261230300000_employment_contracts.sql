-- Employment contracts and salary history.
--
-- Read by HR (hr.contract.read), written with hr.contract.manage, for the entity of the employee.
-- An employee sees their own signed contracts and salary. A manager does not see those of their team.

alter table hr.employee_contracts
  add column job_title text not null default '',
  add column weekly_hours numeric(5,2) not null default 35 check (weekly_hours > 0 and weekly_hours <= 60),
  add column trial_end_date date,
  add column fixed_term_reason text not null default '',
  add column collective_agreement text not null default '',
  add column end_reason text,
  add column notes text not null default '',
  add column created_at timestamptz not null default now(),
  add column updated_at timestamptz not null default now(),
  add constraint contract_type_known check (contract_type in ('permanent', 'fixed_term', 'apprenticeship', 'professionalization', 'internship', 'other')),
  add constraint contract_status_known check (status in ('draft', 'active', 'ended')),
  add constraint contract_end_known check (contract_type in ('permanent', 'other') or end_date is not null),
  add constraint contract_end_reason check (status <> 'ended' or (end_date is not null and end_reason is not null)),
  add constraint contract_trial check (trial_end_date is null or trial_end_date >= start_date);
create index idx_hr_contract_document on hr.employee_contracts (tenant_id, document_id);

alter table hr.compensation_history
  add column reason text not null default '',
  add column created_by uuid references auth.users(id) on delete set null,
  add column created_at timestamptz not null default now(),
  add constraint compensation_one_a_day unique (tenant_id, employee_id, effective_from);
create index idx_hr_compensation_author on hr.compensation_history (created_by);

create function private.require_contracts(p_tenant uuid, p_actor uuid, p_employee uuid) returns hr.employees
language plpgsql stable set search_path = '' as $$
declare e hr.employees;
begin
  select * into e from hr.employees where tenant_id = p_tenant and id = p_employee;
  if not private.has_permission_somewhere(p_tenant, p_actor, 'hr.contract.manage') or not private.tenant_has_feature(p_tenant, 'hr') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if e.id is null or not private.has_permission(p_tenant, p_actor, 'hr.contract.manage', e.entity_id) then
    raise exception 'Salarié introuvable.' using errcode = 'P0002';
  end if;
  return e;
end $$;

create function private.lock_contract(p_tenant uuid, p_actor uuid, p_id uuid) returns hr.employee_contracts
language plpgsql set search_path = '' as $$
declare c hr.employee_contracts;
begin
  select * into c from hr.employee_contracts where tenant_id = p_tenant and id = p_id for update;
  if c.id is null then raise exception 'Contrat introuvable.' using errcode = 'P0002'; end if;
  perform private.require_contracts(p_tenant, p_actor, c.employee_id);
  return c;
end $$;

create function hr.contract_overview(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid;
begin
  perform private.require_member(p_tenant, p_actor);
  v_me := private.employee_of(p_tenant, p_actor);
  return (
    with seen as (
      select e.*, private.has_permission(p_tenant, p_actor, 'hr.contract.read', e.entity_id) as is_hr,
        private.has_permission(p_tenant, p_actor, 'hr.contract.manage', e.entity_id) as can_manage
      from hr.employees e where e.tenant_id = p_tenant
    )
    select jsonb_build_object('me', v_me,
      'employees', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', first_name || ' ' || last_name, 'job_title', coalesce(job_title, ''),
        'weekly_hours', weekly_hours, 'can_manage', can_manage) order by last_name, first_name), '[]') from seen where is_hr or can_manage or id = v_me),
      'contracts', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'employee_id', c.employee_id, 'employee', e.first_name || ' ' || e.last_name,
          'contract_type', c.contract_type, 'status', c.status, 'job_title', c.job_title, 'start_date', c.start_date, 'end_date', c.end_date,
          'trial_end_date', c.trial_end_date, 'weekly_hours', c.weekly_hours, 'fixed_term_reason', c.fixed_term_reason, 'collective_agreement', c.collective_agreement,
          'end_reason', c.end_reason, 'file', (select file_name from documents.records where id = c.document_id and current_version > 0), 'can_manage', e.can_manage)
          || case when e.is_hr or e.can_manage then jsonb_build_object('notes', c.notes) else '{}' end
          order by c.status = 'ended', e.last_name, e.first_name, c.start_date desc), '[]')
        from hr.employee_contracts c join seen e on e.id = c.employee_id
        where e.is_hr or e.can_manage or (e.id = v_me and c.status <> 'draft')),
      'salaries', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'employee_id', s.employee_id, 'effective_from', s.effective_from,
          'monthly_gross', s.base_salary, 'reason', s.reason) order by s.effective_from desc), '[]')
        from hr.compensation_history s join seen e on e.id = s.employee_id
        where e.is_hr or e.can_manage or (e.id = v_me and s.effective_from <= billing.today()))));
end $$;

create function hr.save_contract(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r hr.employee_contracts := jsonb_populate_record(null::hr.employee_contracts, p_data); c hr.employee_contracts; e hr.employees; v_id uuid := p_id;
begin
  if p_id is not null then
    c := private.lock_contract(p_tenant, p_actor, p_id);
    if c.status = 'ended' then raise exception 'Un contrat terminé ne peut plus être modifié.'; end if;
    if c.employee_id <> r.employee_id then raise exception 'Un contrat ne change pas de salarié.'; end if;
  end if;
  e := private.require_contracts(p_tenant, p_actor, r.employee_id);
  if r.contract_type not in ('permanent', 'other') and r.end_date is null then raise exception 'Indiquez la date de fin de ce contrat.'; end if;
  if r.contract_type = 'permanent' and r.end_date is not null then raise exception 'Un CDI n''a pas de date de fin. Utilisez « Mettre fin » le jour du départ.'; end if;
  if r.contract_type = 'fixed_term' and trim(r.fixed_term_reason) = '' then raise exception 'Le motif du recours est obligatoire pour un CDD.'; end if;
  if r.end_date < r.start_date then raise exception 'La date de fin précède la date de début.'; end if;
  if r.trial_end_date < r.start_date or r.trial_end_date > r.end_date then raise exception 'La fin de la période d''essai doit être pendant le contrat.'; end if;
  if p_id is null then
    insert into hr.employee_contracts (tenant_id, employee_id, contract_type, start_date, end_date, job_title, weekly_hours, trial_end_date,
      fixed_term_reason, collective_agreement, notes)
    values (p_tenant, e.id, r.contract_type, r.start_date, r.end_date, r.job_title, r.weekly_hours, r.trial_end_date,
      r.fixed_term_reason, r.collective_agreement, r.notes) returning id into v_id;
  else
    update hr.employee_contracts set contract_type = r.contract_type, start_date = r.start_date, end_date = r.end_date, job_title = r.job_title,
      weekly_hours = r.weekly_hours, trial_end_date = r.trial_end_date, fixed_term_reason = r.fixed_term_reason,
      collective_agreement = r.collective_agreement, notes = r.notes, updated_at = now() where id = p_id;
    if c.status = 'active' then perform private.check_contract_overlap(p_id); end if;
  end if;
  -- The salary and the notes stay out of the audit log, which more people can read.
  perform private.log(p_tenant, p_actor, 'contract.saved', 'contract', v_id, jsonb_build_object('name', private.employee_name(e),
    'type', r.contract_type, 'start_date', r.start_date, 'end_date', r.end_date, 'weekly_hours', r.weekly_hours));
  return v_id;
end $$;

create function private.check_contract_overlap(p_id uuid) returns void language plpgsql set search_path = '' as $$
declare c hr.employee_contracts;
begin
  select * into c from hr.employee_contracts where id = p_id;
  perform 1 from hr.employees where id = c.employee_id for update;  -- one contract signed at a time
  if exists (select 1 from hr.employee_contracts x where x.employee_id = c.employee_id and x.id <> c.id and x.status <> 'draft'
      and daterange(x.start_date, x.end_date, '[]') && daterange(c.start_date, c.end_date, '[]')) then
    raise exception 'Ce salarié a déjà un contrat sur cette période. Mettez-y fin d''abord.';
  end if;
end $$;

create function hr.sign_contract(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare c hr.employee_contracts := private.lock_contract(p_tenant, p_actor, p_id); e hr.employees;
begin
  if c.status <> 'draft' then raise exception 'Ce contrat est déjà signé.'; end if;
  perform private.check_contract_overlap(p_id);
  update hr.employee_contracts set status = 'active', updated_at = now() where id = p_id;
  select * into e from hr.employees where id = c.employee_id;
  perform private.log(p_tenant, p_actor, 'contract.signed', 'contract', p_id, jsonb_build_object('name', private.employee_name(e), 'type', c.contract_type));
end $$;

create function hr.end_contract(p_tenant uuid, p_actor uuid, p_id uuid, p_date date, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare c hr.employee_contracts := private.lock_contract(p_tenant, p_actor, p_id); e hr.employees;
begin
  if c.status <> 'active' then raise exception 'Seul un contrat signé peut prendre fin.'; end if;
  if p_date < c.start_date then raise exception 'La date de fin précède la date de début.'; end if;
  if c.end_date is not null and p_date > c.end_date then raise exception 'Ce contrat se termine avant cette date.'; end if;
  update hr.employee_contracts set status = 'ended', end_date = p_date, end_reason = p_reason, trial_end_date = least(trial_end_date, p_date), updated_at = now() where id = p_id;
  select * into e from hr.employees where id = c.employee_id;
  perform private.log(p_tenant, p_actor, 'contract.ended', 'contract', p_id, jsonb_build_object('name', private.employee_name(e), 'end_date', p_date));
end $$;

create function hr.delete_contract(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare c hr.employee_contracts := private.lock_contract(p_tenant, p_actor, p_id);
begin
  if c.status <> 'draft' then raise exception 'Un contrat signé ne se supprime pas.'; end if;
  delete from hr.employee_contracts where id = p_id;
  update documents.records set status = 'archived', updated_at = now() where id = c.document_id;
  perform private.log(p_tenant, p_actor, 'contract.deleted', 'contract', p_id);
end $$;

create function hr.save_salary(p_tenant uuid, p_actor uuid, p_employee uuid, p_effective_from date, p_monthly_gross numeric, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e hr.employees := private.require_contracts(p_tenant, p_actor, p_employee); v_id uuid;
begin
  -- The same date corrects the amount. Any other date keeps the history.
  insert into hr.compensation_history (tenant_id, employee_id, effective_from, base_salary, reason, created_by)
  values (p_tenant, p_employee, p_effective_from, p_monthly_gross, p_reason, p_actor)
  on conflict (tenant_id, employee_id, effective_from) do update set base_salary = excluded.base_salary, reason = excluded.reason, created_by = excluded.created_by, created_at = now()
  returning id into v_id;
  perform private.log(p_tenant, p_actor, 'salary.saved', 'employee', p_employee, jsonb_build_object('name', private.employee_name(e), 'effective_from', p_effective_from));
  return v_id;
end $$;

create function hr.begin_contract_file(p_tenant uuid, p_actor uuid, p_id uuid, p_file_name text, p_mime_type text, p_extension text,
  p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c hr.employee_contracts := private.lock_contract(p_tenant, p_actor, p_id); d documents.records; e hr.employees;
begin
  if c.document_id is null then
    select * into e from hr.employees where id = c.employee_id;
    d := private.new_document(p_tenant, p_actor, e.entity_id, 'HR', 'Contrat : ' || private.employee_name(e), 'confidential', p_file_name);
    update hr.employee_contracts set document_id = d.id where id = c.id;
  else
    select * into d from documents.records where id = c.document_id for update;
  end if;
  return private.reserve_version(d, p_actor, p_file_name, p_mime_type, p_extension, p_file_size, p_checksum, p_provider);
end $$;

create function hr.open_contract_file(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c hr.employee_contracts; e hr.employees; d documents.records;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into c from hr.employee_contracts where tenant_id = p_tenant and id = p_id;
  select * into e from hr.employees where id = c.employee_id;
  if c.id is null or not (private.has_permission(p_tenant, p_actor, 'hr.contract.read', e.entity_id) or private.has_permission(p_tenant, p_actor, 'hr.contract.manage', e.entity_id)
      or (c.status <> 'draft' and e.id is not distinct from private.employee_of(p_tenant, p_actor))) then
    raise exception 'Contrat introuvable.' using errcode = 'P0002';
  end if;
  select * into d from documents.records where id = c.document_id;
  return private.open_document(p_actor, d, null);
end $$;

revoke all on hr.employee_contracts, hr.compensation_history from anon, authenticated;
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'hr'::regnamespace and p.proname in ('contract_overview', 'save_contract',
      'sign_contract', 'end_contract', 'delete_contract', 'save_salary', 'begin_contract_file', 'open_contract_file') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace
      and p.proname in ('require_contracts', 'lock_contract', 'check_contract_overlap') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
