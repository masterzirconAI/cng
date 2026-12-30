-- Payroll preparation: the elements of the month, their approval, the export for the payroll software or
-- the accountant, then the payslips given to the employees.
--
-- CNG does not compute contributions, income tax nor net pay: these come from the payroll software.

alter table payroll.pay_periods
  add column entity_id uuid not null,
  add column created_by uuid references auth.users(id) on delete set null,
  add column approved_by uuid references auth.users(id) on delete set null,
  add column approved_at timestamptz,
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  drop constraint pay_periods_tenant_id_period_start_period_end_key,
  add constraint pay_period_once unique (tenant_id, entity_id, period_start),
  add constraint pay_period_month check (extract(day from period_start) = 1 and period_end = (period_start + interval '1 month - 1 day')::date),
  add constraint pay_period_status_known check (status in ('open', 'approved'));
alter table payroll.pay_components
  add column unit text not null default 'amount' check (unit in ('amount', 'hours', 'days')),
  add column is_active boolean not null default true,
  add constraint component_type_known check (component_type in ('earning', 'deduction'));
alter table payroll.payslips
  add column facts jsonb,              -- the elements of the month, frozen by the approval
  add column note text not null default '',
  add column published_at timestamptz,
  add constraint payslip_once unique (tenant_id, pay_period_id, employee_id),
  add constraint payslip_status_known check (status in ('draft', 'published')),
  add constraint payslip_published check (status = 'draft' or (published_at is not null and document_id is not null));
alter table payroll.payslip_lines add constraint payslip_line_once unique (tenant_id, payslip_id, component_id);
create index idx_pay_periods_authors on payroll.pay_periods (created_by);
create index idx_payslips_period on payroll.payslips (tenant_id, pay_period_id);
create index idx_payslips_document on payroll.payslips (tenant_id, document_id);
create index idx_payslip_lines_component on payroll.payslip_lines (tenant_id, component_id);

-- Managers and accountants could write payslips straight from the browser.
revoke all on all tables in schema payroll from anon, authenticated;

create function private.payroll_period(p_tenant uuid, p_actor uuid, p_id uuid, p_permission text) returns payroll.pay_periods
language plpgsql set search_path = '' as $$
declare p payroll.pay_periods;
begin
  select * into p from payroll.pay_periods where tenant_id = p_tenant and id = p_id for update;
  if p.id is null or not private.has_permission(p_tenant, p_actor, 'payroll.read', p.entity_id) then
    raise exception 'Période de paie introuvable.' using errcode = 'P0002';
  end if;
  if p_permission <> 'payroll.read' then perform private.require_right(p_tenant, p_actor, p_permission, 'payroll', p.entity_id); end if;
  return p;
end $$;

create function private.month_name(p_date date) returns text language sql immutable set search_path = '' as $$
  select (array['janvier', 'février', 'mars', 'avril', 'mai', 'juin', 'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre'])[extract(month from p_date)::int]
    || ' ' || extract(year from p_date)
$$;

-- What the other modules know about one employee for the month.
create function private.pay_facts(p_employee uuid, p_start date, p_end date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('employee_number', e.employee_number, 'name', private.employee_name(e),
    'contract_type', c.contract_type, 'weekly_hours', c.weekly_hours, 'entry', case when c.start_date >= p_start then c.start_date end, 'exit', case when c.end_date <= p_end then c.end_date end,
    'monthly_gross', (select base_salary from hr.compensation_history s where s.employee_id = e.id and s.effective_from <= p_end order by s.effective_from desc limit 1),
    'raised_on', (select max(effective_from) from hr.compensation_history s where s.employee_id = e.id and s.effective_from > p_start and s.effective_from <= p_end
      and exists (select 1 from hr.compensation_history o where o.employee_id = e.id and o.effective_from < s.effective_from)),
    'hours', (select coalesce(sum(t.hours), 0) from time_tracking.time_entries t join time_tracking.timesheets s on s.id = t.timesheet_id
      where s.employee_id = e.id and s.status = 'approved' and t.work_date between p_start and p_end),
    'absences', (select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'is_paid', x.is_paid, 'days', x.days) order by x.name), '[]') from (
      select t.name, t.is_paid, sum(hr.count_leave_days(greatest(l.start_date, p_start), least(l.end_date, p_end), l.starts_at_noon and l.start_date >= p_start, l.ends_at_noon and l.end_date <= p_end)) as days
      from hr.leave_requests l join hr.leave_types t on t.id = l.leave_type_id
      where l.employee_id = e.id and l.status = 'approved' and l.start_date <= p_end and l.end_date >= p_start group by t.id) x where x.days > 0),
    'expenses', (select coalesce(sum(amount), 0) from finance.expenses x where x.employee_id = e.id and x.status = 'approved' and x.expense_date <= p_end),
    'pending', (select count(*) from hr.leave_requests l where l.employee_id = e.id and l.status = 'submitted' and l.start_date <= p_end and l.end_date >= p_start)
      + (select count(*) from time_tracking.timesheets s where s.employee_id = e.id and s.status = 'submitted' and s.period_start <= p_end and s.period_end >= p_start))
  from hr.employees e
  -- The last contract of the month, when there are two.
  cross join lateral (select * from hr.employee_contracts c where c.employee_id = e.id and c.status <> 'draft' and c.start_date <= p_end and (c.end_date is null or c.end_date >= p_start)
    order by c.start_date desc limit 1) c
  where e.id = p_employee
$$;

create function payroll.overview(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid;
begin
  perform private.require_member(p_tenant, p_actor);
  v_me := private.employee_of(p_tenant, p_actor);
  return jsonb_build_object(
    'mine', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'month', p.period_start, 'gross', s.gross_amount, 'net', s.net_amount, 'published_at', s.published_at) order by p.period_start desc), '[]')
      from payroll.payslips s join payroll.pay_periods p on p.id = s.pay_period_id where s.tenant_id = p_tenant and s.employee_id = v_me and s.status = 'published'),
    'periods', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'entity_id', p.entity_id, 'month', p.period_start, 'status', p.status, 'approved_by', private.email_of(p.approved_by),
        'payslips', (select count(*) from payroll.payslips where pay_period_id = p.id), 'published', (select count(*) from payroll.payslips where pay_period_id = p.id and status = 'published'))
        order by p.period_start desc, p.entity_id), '[]')
      from payroll.pay_periods p where p.tenant_id = p_tenant and private.has_permission(p_tenant, p_actor, 'payroll.read', p.entity_id)),
    'components', case when private.has_permission_somewhere(p_tenant, p_actor, 'payroll.read') then
      (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'component_type', component_type, 'unit', unit, 'is_active', is_active) order by name), '[]')
       from payroll.pay_components where tenant_id = p_tenant) else '[]' end);
end $$;

create function payroll.create_period(p_tenant uuid, p_actor uuid, p_entity uuid, p_month date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_start date := date_trunc('month', p_month)::date;
begin
  perform private.check_entity(p_tenant, p_entity);
  perform private.require_right(p_tenant, p_actor, 'payroll.manage', 'payroll', p_entity);
  if v_start > billing.today() + 31 then raise exception 'Ce mois est trop loin.'; end if;
  insert into payroll.pay_components (tenant_id, code, name, component_type, unit)
  select p_tenant, x.* from (values ('HS25', 'Heures supplémentaires à 25 %', 'earning', 'hours'), ('HS50', 'Heures supplémentaires à 50 %', 'earning', 'hours'),
    ('PRIME', 'Prime', 'earning', 'amount'), ('ACOMPTE', 'Acompte déjà versé', 'deduction', 'amount')) x
  where not exists (select 1 from payroll.pay_components where tenant_id = p_tenant) on conflict do nothing;
  insert into payroll.pay_periods (tenant_id, entity_id, period_start, period_end, created_by)
  values (p_tenant, p_entity, v_start, (v_start + interval '1 month - 1 day')::date, p_actor)
  on conflict on constraint pay_period_once do nothing returning id into v_id;
  if v_id is null then raise exception 'La paie de ce mois existe déjà.'; end if;
  perform private.log(p_tenant, p_actor, 'pay_period.created', 'pay_period', v_id, jsonb_build_object('name', private.month_name(v_start)));
  return v_id;
end $$;

create function payroll.get_period(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p payroll.pay_periods := private.payroll_period(p_tenant, p_actor, p_id, 'payroll.read');
begin
  return jsonb_build_object('id', p.id, 'entity_id', p.entity_id, 'month', p.period_start, 'status', p.status, 'approved_by', private.email_of(p.approved_by), 'approved_at', p.approved_at,
    'can_manage', private.has_permission(p_tenant, p_actor, 'payroll.manage', p.entity_id),
    'can_approve', private.has_permission(p_tenant, p_actor, 'payroll.approve', p.entity_id) and (p.created_by is distinct from p_actor or private.has_permission(p_tenant, p_actor, 'tenant.manage')),
    -- Active employees whom nobody would pay, for want of a signed contract.
    'without_contract', case when p.status = 'open' then (select coalesce(jsonb_agg(private.employee_name(e) order by e.last_name), '[]') from hr.employees e
      where e.tenant_id = p_tenant and e.entity_id = p.entity_id and e.status in ('active', 'on_leave') and private.pay_facts(e.id, p.period_start, p.period_end) is null) else '[]' end,
    'items', (select coalesce(jsonb_agg(x.facts || jsonb_build_object('employee_id', x.employee_id, 'payslip_id', s.id, 'note', coalesce(s.note, ''), 'status', coalesce(s.status, 'draft'),
        'gross', s.gross_amount, 'net', s.net_amount, 'file', (select file_name from documents.records where id = s.document_id and current_version > 0),
        'lines', (select coalesce(jsonb_agg(jsonb_build_object('component_id', l.component_id, 'quantity', l.amount) order by c.name), '[]')
          from payroll.payslip_lines l join payroll.pay_components c on c.id = l.component_id where l.payslip_id = s.id)) order by x.facts ->> 'name'), '[]')
      from (select e.id as employee_id, private.pay_facts(e.id, p.period_start, p.period_end) as facts from hr.employees e where p.status = 'open' and e.tenant_id = p_tenant and e.entity_id = p.entity_id
        union all select employee_id, facts from payroll.payslips where p.status = 'approved' and pay_period_id = p.id) x
      left join payroll.payslips s on s.pay_period_id = p.id and s.employee_id = x.employee_id where x.facts is not null));
end $$;

create function private.ensure_payslip(p payroll.pay_periods, p_employee uuid) returns uuid
language plpgsql set search_path = '' as $$
declare v_id uuid; e hr.employees;
begin
  select * into e from hr.employees where tenant_id = p.tenant_id and id = p_employee and entity_id = p.entity_id;
  if e.id is null or private.pay_facts(e.id, p.period_start, p.period_end) is null then raise exception 'Ce salarié n''a pas de contrat signé sur ce mois.'; end if;
  insert into payroll.payslips (tenant_id, pay_period_id, employee_id, payslip_number)
  values (p.tenant_id, p.id, e.id, 'BP-' || to_char(p.period_start, 'YYYYMM') || '-' || (select code from core.entities where id = p.entity_id) || '-' || e.employee_number)
  on conflict (tenant_id, pay_period_id, employee_id) do nothing;
  select id into v_id from payroll.payslips where pay_period_id = p.id and employee_id = e.id;
  return v_id;
end $$;

-- p_lines: [{"component_id": id, "quantity": number}, ...], the whole list.
create function payroll.save_elements(p_tenant uuid, p_actor uuid, p_id uuid, p_employee uuid, p_note text, p_lines jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare p payroll.pay_periods := private.payroll_period(p_tenant, p_actor, p_id, 'payroll.manage'); v_id uuid; e hr.employees;
begin
  if p.status <> 'open' then raise exception 'Les éléments de ce mois sont déjà validés.'; end if;
  v_id := private.ensure_payslip(p, p_employee);
  if exists (select 1 from jsonb_array_elements(p_lines) l where not exists (select 1 from payroll.pay_components c where c.tenant_id = p_tenant and c.id = (l ->> 'component_id')::uuid)) then
    raise exception 'Élément de paie introuvable.' using errcode = 'P0002';
  end if;
  if (select count(*) <> count(distinct l ->> 'component_id') from jsonb_array_elements(p_lines) l) then raise exception 'Un élément est présent deux fois.'; end if;
  delete from payroll.payslip_lines where payslip_id = v_id;
  insert into payroll.payslip_lines (tenant_id, payslip_id, component_id, amount)
  select p_tenant, v_id, (l ->> 'component_id')::uuid, (l ->> 'quantity')::numeric from jsonb_array_elements(p_lines) l;
  update payroll.payslips set note = p_note where id = v_id;
  select * into e from hr.employees where id = p_employee;
  perform private.log(p_tenant, p_actor, 'pay_elements.saved', 'payslip', v_id, jsonb_build_object('name', private.employee_name(e)));
end $$;

create function payroll.approve_period(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare p payroll.pay_periods := private.payroll_period(p_tenant, p_actor, p_id, 'payroll.approve'); e record; v_id uuid; v_facts jsonb; v_count int := 0;
begin
  if p.status <> 'open' then raise exception 'Les éléments de ce mois sont déjà validés.'; end if;
  if p.created_by is not distinct from p_actor and not private.has_permission(p_tenant, p_actor, 'tenant.manage') then
    raise exception 'Une autre personne doit valider la paie que vous avez préparée.';
  end if;
  for e in select id, private.employee_name(x) as name from hr.employees x where tenant_id = p_tenant and entity_id = p.entity_id loop
    v_facts := private.pay_facts(e.id, p.period_start, p.period_end);
    if v_facts is null then continue; end if;
    if v_facts ->> 'monthly_gross' is null then raise exception 'Le salaire de % n''est pas renseigné.', e.name; end if;
    if (v_facts ->> 'pending')::int > 0 then raise exception 'Des absences ou des heures de % attendent encore une validation.', e.name; end if;
    v_id := private.ensure_payslip(p, e.id);
    update payroll.payslips set facts = v_facts where id = v_id;
    v_count := v_count + 1;
  end loop;
  if v_count = 0 then raise exception 'Aucun salarié n''a de contrat signé sur ce mois.'; end if;
  delete from payroll.payslips where pay_period_id = p.id and facts is null;  -- their contract was changed since
  update payroll.pay_periods set status = 'approved', approved_by = p_actor, approved_at = now() where id = p.id;
  perform private.log(p_tenant, p_actor, 'pay_period.approved', 'pay_period', p.id, jsonb_build_object('name', private.month_name(p.period_start)));
end $$;

create function payroll.reopen_period(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare p payroll.pay_periods := private.payroll_period(p_tenant, p_actor, p_id, 'payroll.approve');
begin
  if p.status <> 'approved' then raise exception 'Ce mois est déjà ouvert.'; end if;
  if exists (select 1 from payroll.payslips where pay_period_id = p.id and document_id is not null) then raise exception 'Des bulletins ont déjà été ajoutés pour ce mois.'; end if;
  update payroll.payslips set facts = null where pay_period_id = p.id;
  update payroll.pay_periods set status = 'open', approved_by = null, approved_at = null where id = p.id;
  perform private.log(p_tenant, p_actor, 'pay_period.reopened', 'pay_period', p.id, jsonb_build_object('name', private.month_name(p.period_start)));
end $$;

create function payroll.save_component(p_tenant uuid, p_actor uuid, p_id uuid, p_code text, p_name text, p_component_type text, p_unit text, p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; c payroll.pay_components;
begin
  perform private.require_right(p_tenant, p_actor, 'payroll.manage', 'payroll');
  if exists (select 1 from payroll.pay_components where tenant_id = p_tenant and code = p_code and id is distinct from p_id) then raise exception 'Ce code est déjà utilisé.'; end if;
  if p_id is null then
    insert into payroll.pay_components (tenant_id, code, name, component_type, unit, is_active) values (p_tenant, p_code, p_name, p_component_type, p_unit, p_is_active) returning id into v_id;
  else
    select * into c from payroll.pay_components where tenant_id = p_tenant and id = p_id for update;
    if c.id is null then raise exception 'Élément de paie introuvable.' using errcode = 'P0002'; end if;
    if (c.unit, c.component_type) is distinct from (p_unit, p_component_type) and exists (select 1 from payroll.payslip_lines where component_id = p_id) then
      raise exception 'Cet élément est déjà utilisé : son type et son unité ne changent plus.';
    end if;
    update payroll.pay_components set code = p_code, name = p_name, component_type = p_component_type, unit = p_unit, is_active = p_is_active where id = p_id;
  end if;
  perform private.log(p_tenant, p_actor, 'pay_component.saved', 'pay_component', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;

-- Payslips -----------------------------------------------------------------------------------

create function private.lock_payslip(p_tenant uuid, p_actor uuid, p_id uuid) returns payroll.payslips
language plpgsql set search_path = '' as $$
declare s payroll.payslips; p payroll.pay_periods;
begin
  select * into s from payroll.payslips where tenant_id = p_tenant and id = p_id;
  if s.id is null then raise exception 'Bulletin introuvable.' using errcode = 'P0002'; end if;
  p := private.payroll_period(p_tenant, p_actor, s.pay_period_id, 'payroll.manage');
  if p.status <> 'approved' then raise exception 'Validez d''abord les éléments du mois.'; end if;
  return s;
end $$;

create function payroll.begin_payslip_file(p_tenant uuid, p_actor uuid, p_id uuid, p_file_name text, p_mime_type text, p_extension text,
  p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s payroll.payslips := private.lock_payslip(p_tenant, p_actor, p_id); d documents.records; p payroll.pay_periods;
begin
  if p_mime_type <> 'application/pdf' then raise exception 'Un bulletin de paie doit être un fichier PDF.'; end if;
  if s.document_id is null then
    select * into p from payroll.pay_periods where id = s.pay_period_id;
    d := private.new_document(p_tenant, p_actor, p.entity_id, 'PAYROLL', 'Bulletin : ' || (s.facts ->> 'name') || ', ' || private.month_name(p.period_start), 'confidential', p_file_name);
    update payroll.payslips set document_id = d.id where id = s.id;
  else
    select * into d from documents.records where id = s.document_id for update;
  end if;
  return private.reserve_version(d, p_actor, p_file_name, p_mime_type, p_extension, p_file_size, p_checksum, p_provider);
end $$;

-- A second call corrects the amounts.
create function payroll.publish_payslip(p_tenant uuid, p_actor uuid, p_id uuid, p_gross numeric, p_net numeric) returns void
language plpgsql security definer set search_path = '' as $$
declare s payroll.payslips := private.lock_payslip(p_tenant, p_actor, p_id); p payroll.pay_periods;
begin
  if not exists (select 1 from documents.records where id = s.document_id and current_version > 0) then raise exception 'Ajoutez d''abord le fichier du bulletin.'; end if;
  if p_net > p_gross * 2 then raise exception 'Vérifiez le net : il dépasse le double du brut.'; end if;
  update payroll.payslips set status = 'published', published_at = coalesce(published_at, now()), gross_amount = p_gross, net_amount = p_net where id = s.id;
  select * into p from payroll.pay_periods where id = s.pay_period_id;
  if s.status = 'draft' then
    perform private.notify(p_tenant, (select user_id from hr.employees where id = s.employee_id), 'payroll', 'Votre bulletin de ' || private.month_name(p.period_start) || ' est disponible', '');
  end if;
  perform private.log(p_tenant, p_actor, 'payslip.published', 'payslip', s.id, jsonb_build_object('name', s.facts ->> 'name', 'number', s.payslip_number));
end $$;

create function payroll.open_payslip(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s payroll.payslips; p payroll.pay_periods; d documents.records;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into s from payroll.payslips where tenant_id = p_tenant and id = p_id;
  select * into p from payroll.pay_periods where id = s.pay_period_id;
  if s.id is null or not (private.has_permission(p_tenant, p_actor, 'payroll.read', p.entity_id)
      or (s.status = 'published' and s.employee_id is not distinct from private.employee_of(p_tenant, p_actor))) then
    raise exception 'Bulletin introuvable.' using errcode = 'P0002';
  end if;
  select * into d from documents.records where id = s.document_id;
  return private.open_document(p_actor, d, null);
end $$;

create function payroll.log_export(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare p payroll.pay_periods := private.payroll_period(p_tenant, p_actor, p_id, 'payroll.read');
begin
  perform private.log(p_tenant, p_actor, 'pay_period.exported', 'pay_period', p.id, jsonb_build_object('name', private.month_name(p.period_start)));
end $$;

revoke all on all functions in schema payroll from public, anon, authenticated;
grant usage on schema payroll to service_role;
grant execute on all functions in schema payroll to service_role;
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace
      and p.proname in ('payroll_period', 'month_name', 'pay_facts', 'ensure_payslip', 'lock_payslip') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
