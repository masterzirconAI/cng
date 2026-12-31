-- Leave credited every month without anyone, following the rule of each leave type.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

alter table hr.leave_types
  add column accrual_per_year numeric(5,2) check (accrual_per_year between 0.01 and 100),  -- null: only credited by hand
  add column accrual_from date,          -- first month credited automatically
  add column period_month integer not null default 6 check (period_month between 1 and 12),  -- the acquisition year starts on this month
  add column accrual_round_up boolean not null default true,  -- to a whole day at the end of the acquisition year (art. L3141-7)
  add column accrual_share numeric(5,2) not null default 100 check (accrual_share between 0 and 100),  -- what an absence of this type still earns
  add column accrual_checked_on date,
  add check ((accrual_per_year is null) = (accrual_from is null)), add check (accrual_per_year is null or tracks_balance);
alter table hr.leave_movements add column accrual_period date, add column accrual_month date, add check ((accrual_period is null) = (accrual_month is null));
create index on hr.leave_movements (employee_id, leave_type_id, accrual_period) where accrual_period is not null;

-- Sick leave earns 2 working days a month instead of 2.5 (art. L3141-5-1), unpaid leave earns nothing. An accident at work earns everything.
update hr.leave_types set accrual_share = case code when 'MAL' then 80 when 'CSS' then 0 else 100 end where code in ('MAL', 'CSS');
create or replace function private.create_leave_types() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into hr.leave_types (tenant_id, code, name, is_paid, requires_approval, tracks_balance, accrual_share) values
    (new.id, 'CP', 'Congés payés', true, true, true, 100), (new.id, 'RTT', 'RTT', true, true, true, 100),
    (new.id, 'CSS', 'Congé sans solde', false, true, false, 0), (new.id, 'MAL', 'Arrêt maladie', false, false, false, 80),
    (new.id, 'AT', 'Accident du travail ou maladie professionnelle', false, false, false, 100), (new.id, 'MAT', 'Maternité, paternité ou adoption', false, false, false, 100)
  on conflict do nothing;
  return new;
end $$;
insert into hr.leave_types (tenant_id, code, name, is_paid, requires_approval, tracks_balance)
  select t.id, x.* from platform.tenants t, (values ('AT', 'Accident du travail ou maladie professionnelle', false, false, false), ('MAT', 'Maternité, paternité ou adoption', false, false, false)) x
  on conflict do nothing;

select pg_temp.patch('hr.save_leave_type'::regproc,
  'tracks_balance, is_active)', 'tracks_balance, is_active, accrual_per_year, accrual_from, period_month, accrual_round_up, accrual_share)',
  'r.tracks_balance, r.is_active) returning', 'r.tracks_balance, r.is_active, r.accrual_per_year, r.accrual_from, r.period_month, r.accrual_round_up, r.accrual_share) returning',
  'is_active = r.is_active where', 'is_active = r.is_active, accrual_per_year = r.accrual_per_year, accrual_from = r.accrual_from, period_month = r.period_month,
      accrual_round_up = r.accrual_round_up, accrual_share = r.accrual_share, accrual_checked_on = null where',
  'perform private.require_hr(p_tenant, p_actor);', 'perform private.require_hr(p_tenant, p_actor);
  r.accrual_from := date_trunc(''month'', r.accrual_from)::date;');
select pg_temp.patch('hr.leave_overview'::regproc, 'to_jsonb(t) - ''tenant_id''', 'to_jsonb(t) - ''tenant_id'' - ''accrual_checked_on''');

-- What an employee earned from p_first to p_last, two first days of months: each working day of a month weighs the same.
create function private.earned_leave(e hr.employees, t hr.leave_types, p_first date, p_last date) returns numeric language sql stable set search_path = '' as $$
  with days as (
    select d::date as day, date_trunc('month', d)::date as month from generate_series(p_first::timestamp, p_last + interval '1 month' - interval '1 day', interval '1 day') d
    where extract(isodow from d) < 6 and not hr.is_public_holiday(d::date)
  ), weights as (
    select d.month, case when d.day < e.hire_date or d.day > e.termination_date then 0 else 1 - least(1, coalesce((
        select sum((1 - a.accrual_share / 100) * (1 - case when r.starts_at_noon and d.day = r.start_date then 0.5 else 0 end - case when r.ends_at_noon and d.day = r.end_date then 0.5 else 0 end))
        from hr.leave_requests r join hr.leave_types a on a.id = r.leave_type_id where r.employee_id = e.id and r.status = 'approved' and a.accrual_share < 100 and d.day between r.start_date and r.end_date), 0)) end as weight
    from days d)
  select coalesce(sum(t.accrual_per_year / 12 * share), 0) from (select avg(weight) as share from weights group by month) m
$$;

-- Brings the credits of one acquisition year up to a month. Run again after a change, it only adds the difference.
create function private.accrue(e hr.employees, t hr.leave_types, p_period date, p_month date) returns void language plpgsql set search_path = '' as $$
declare v_first date := greatest(p_period, t.accrual_from); v_due numeric; v_given numeric; v_new boolean;
begin
  if v_first > p_month then return; end if;
  v_due := round(private.earned_leave(e, t, v_first, p_month), 2);
  if t.accrual_round_up and p_month = (p_period + interval '11 months')::date then v_due := ceil(v_due); end if;
  select coalesce(sum(days), 0), not coalesce(bool_or(accrual_month = p_month), false) into v_given, v_new from hr.leave_movements
    where employee_id = e.id and leave_type_id = t.id and accrual_period = p_period;
  if v_due <> v_given then
    insert into hr.leave_movements (tenant_id, employee_id, leave_type_id, days, reason, accrual_period, accrual_month)
    values (e.tenant_id, e.id, t.id, v_due - v_given, case when v_new then 'Acquis jusqu''à fin ' else 'Régularisation à fin ' end || to_char(p_month, 'MM/YYYY'), p_period, p_month);
  end if;
end $$;

-- Once a day for each type: the last finished month, and the year before for what was entered late.
create function hr.run_accruals(p_today date default null) returns integer language plpgsql security definer set search_path = '' as $$
declare v_today date := coalesce(p_today, billing.today()); v_month date := (date_trunc('month', v_today) - interval '1 month')::date; v_period date; t hr.leave_types; e hr.employees; v_count integer := 0;
begin
  for t in select l.* from hr.leave_types l join platform.tenants n on n.id = l.tenant_id and n.status in ('trial', 'active')
      where l.accrual_per_year is not null and l.is_active and l.accrual_from <= v_month and l.accrual_checked_on is distinct from v_today and private.tenant_has_feature(l.tenant_id, 'hr')
      for update of l skip locked loop
    v_period := make_date(extract(year from v_month)::integer - case when extract(month from v_month) < t.period_month then 1 else 0 end, t.period_month, 1);
    for e in select * from hr.employees where tenant_id = t.tenant_id and (status in ('active', 'on_leave') or (status = 'terminated' and termination_date >= v_period - interval '1 year')) loop
      perform private.accrue(e, t, (v_period - interval '1 year')::date, (v_period - interval '1 month')::date);
      perform private.accrue(e, t, v_period, v_month);
      v_count := v_count + 1;
    end loop;
    update hr.leave_types set accrual_checked_on = v_today where id = t.id;
  end loop;
  return v_count;
end $$;

-- Why a balance is what it is: credits and approved leave, for the employee and the people in charge.
create function hr.leave_history(p_tenant uuid, p_actor uuid, p_employee uuid, p_type uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare e hr.employees;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into e from hr.employees where tenant_id = p_tenant and id = p_employee;
  if e.id is null or not (e.id is not distinct from private.employee_of(p_tenant, p_actor) or private.can_decide(p_tenant, p_actor, e.id, 'hr.leave.approve')
      or private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id)) then
    raise exception 'Salarié introuvable.' using errcode = 'P0002'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.date desc, x.days), '[]') from (
    select (created_at at time zone 'Europe/Paris')::date as date, days, reason, accrual_month is not null as automatic from hr.leave_movements where employee_id = p_employee and leave_type_id = p_type
    union all select start_date, -requested_days, 'Congé du ' || to_char(start_date, 'DD/MM/YYYY') || ' au ' || to_char(end_date, 'DD/MM/YYYY'), false from hr.leave_requests
      where employee_id = p_employee and leave_type_id = p_type and status = 'approved') x);
end $$;

revoke all on function private.earned_leave, private.accrue, hr.run_accruals, hr.leave_history from public, anon, authenticated;
grant execute on function hr.run_accruals, hr.leave_history to service_role;
