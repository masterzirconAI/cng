-- Expenses with their VAT and the official mileage scale, a calendar of absences, approvals handed over during an absence, contracts signed at the end of the electronic signature.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

-- 1. Vehicles and mileage scale

-- Yearly total for a distance d: d x rate_1, then d x rate_2 + fixed_2, then d x rate_3.
create table hr.mileage_rates (
  year integer not null,
  kind text not null check (kind in ('car', 'motorcycle', 'moped')),
  min_power integer not null,
  limit_1 integer not null, limit_2 integer not null,
  rate_1 numeric(5, 3) not null, rate_2 numeric(5, 3) not null, fixed_2 integer not null, rate_3 numeric(5, 3) not null,
  primary key (year, kind, min_power)
);
-- Scale published for 2026: service-public.gouv.fr/particuliers/actualites/A14686. It stays in use until a later one is added.
insert into hr.mileage_rates values
  (2026, 'car', 1, 5000, 20000, 0.529, 0.316, 1065, 0.370), (2026, 'car', 4, 5000, 20000, 0.606, 0.340, 1330, 0.407), (2026, 'car', 5, 5000, 20000, 0.636, 0.357, 1395, 0.427),
  (2026, 'car', 6, 5000, 20000, 0.665, 0.374, 1457, 0.447), (2026, 'car', 7, 5000, 20000, 0.697, 0.394, 1515, 0.470),
  (2026, 'motorcycle', 1, 3000, 6000, 0.395, 0.099, 891, 0.248), (2026, 'motorcycle', 3, 3000, 6000, 0.468, 0.082, 1158, 0.275), (2026, 'motorcycle', 6, 3000, 6000, 0.606, 0.079, 1583, 0.343),
  (2026, 'moped', 1, 3000, 6000, 0.315, 0.079, 711, 0.198);

create table hr.vehicles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  employee_id uuid not null,
  name text not null check (length(name) between 1 and 100),
  kind text not null check (kind in ('car', 'motorcycle', 'moped')),
  power integer not null check (power between 1 and 100),
  is_electric boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, id),
  foreign key (tenant_id, employee_id) references hr.employees (tenant_id, id)
);
create index on hr.vehicles (tenant_id, employee_id);
alter table hr.mileage_rates enable row level security;
alter table hr.vehicles enable row level security;
revoke all on hr.mileage_rates, hr.vehicles from public, anon, authenticated;

alter table finance.expenses add column vat_amount numeric(14, 2) not null default 0 check (vat_amount >= 0), add column vehicle_id uuid, add column distance_km numeric(8, 1) check (distance_km > 0),
  add foreign key (tenant_id, vehicle_id) references hr.vehicles (tenant_id, id), add check (vat_amount = 0 or category not in ('transport', 'lodging', 'mileage'));
create index on finance.expenses (tenant_id, vehicle_id) where vehicle_id is not null;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('expenses.mileage_rate', 'tenant', 'Notes de frais', 20, 'Prix du kilomètre (€)', '0 : barème officiel de l''administration, selon la puissance du véhicule et la distance de l''année.', 'amount', '0', 0, 5),
  ('expenses.fuel_vat_share', 'tenant', 'Notes de frais', 21, 'TVA récupérée sur le carburant (%)', '80 pour une voiture de tourisme, 100 pour un utilitaire.', 'integer', '80', 0, 100),
  ('leave.team_calendar', 'tenant', 'Congés', 20, 'Montrer les absences entre collègues', 'Dans le calendrier, chacun voit les absences acceptées de son équipe, sans leur type.', 'boolean', 'true', null, null);

create function private.mileage_scale(v hr.vehicles, p_year integer, p_km numeric) returns numeric language sql stable set search_path = '' as $$
  select case when p_km <= r.limit_1 then p_km * r.rate_1 when p_km <= r.limit_2 then p_km * r.rate_2 + r.fixed_2 else p_km * r.rate_3 end * case when v.is_electric then 1.2 else 1 end
  from hr.mileage_rates r where r.kind = v.kind and r.min_power <= v.power order by r.year <= p_year desc, case when r.year <= p_year then -r.year else r.year end, r.min_power desc limit 1
$$;
-- The scale applies to the distance of the whole year: a trip is worth what it adds to the total.
create function private.mileage_amount(v hr.vehicles, p_date date, p_km numeric, p_except uuid) returns numeric language plpgsql stable set search_path = '' as $$
declare v_fixed numeric := private.setting_number(v.tenant_id, 'expenses.mileage_rate'); v_year integer := extract(year from p_date); v_before numeric;
begin
  if v_fixed > 0 then return round(p_km * v_fixed, 2); end if;
  select coalesce(sum(distance_km), 0) into v_before from finance.expenses where tenant_id = v.tenant_id and vehicle_id = v.id and id is distinct from p_except
    and status in ('submitted', 'approved', 'reimbursed') and extract(year from expense_date) = v_year;
  return round(private.mileage_scale(v, v_year, v_before + p_km) - private.mileage_scale(v, v_year, v_before), 2);
end $$;
create function private.own_vehicle(p_tenant uuid, p_employee uuid, p_id uuid) returns hr.vehicles language plpgsql stable set search_path = '' as $$
declare v hr.vehicles; begin
  select * into v from hr.vehicles where tenant_id = p_tenant and employee_id = p_employee and id = p_id;
  if v.id is null then raise exception 'Véhicule introuvable.' using errcode = 'P0002'; end if;
  return v;
end $$;
create function hr.mileage_amount(p_tenant uuid, p_actor uuid, p_vehicle uuid, p_date date, p_distance numeric, p_id uuid) returns numeric language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  return private.mileage_amount(private.own_vehicle(p_tenant, private.require_employee(p_tenant, p_actor), p_vehicle), p_date, p_distance, p_id);
end $$;
-- A vehicle already used keeps its power: a change would make past amounts wrong.
create function hr.save_vehicle(p_tenant uuid, p_actor uuid, p_id uuid, p_name text, p_kind text, p_power integer, p_is_electric boolean, p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_me uuid; v hr.vehicles; v_id uuid := p_id;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  v_me := private.require_employee(p_tenant, p_actor);
  if p_id is null then
    insert into hr.vehicles (tenant_id, employee_id, name, kind, power, is_electric, is_active) values (p_tenant, v_me, p_name, p_kind, p_power, p_is_electric, p_is_active) returning id into v_id;
  else
    v := private.own_vehicle(p_tenant, v_me, p_id);
    if (v.kind, v.power, v.is_electric) is distinct from (p_kind, p_power, p_is_electric) and exists (select 1 from finance.expenses where tenant_id = p_tenant and vehicle_id = p_id) then
      raise exception 'Ce véhicule a déjà servi : ajoutez-en un nouveau et désactivez celui-ci.';
    end if;
    update hr.vehicles set name = p_name, kind = p_kind, power = p_power, is_electric = p_is_electric, is_active = p_is_active where id = p_id;
  end if;
  return v_id;
end $$;

drop function hr.save_expense(uuid, uuid, uuid, date, text, text, numeric, boolean);
create function hr.save_expense(p_tenant uuid, p_actor uuid, p_id uuid, p_date date, p_category text, p_description text, p_amount numeric, p_vat_amount numeric, p_vehicle uuid, p_distance_km numeric, p_submit boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_me uuid; v_id uuid := p_id; v_status text; v hr.vehicles; v_amount numeric := p_amount; v_mileage boolean := p_category = 'mileage';
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  v_me := private.require_employee(p_tenant, p_actor);
  if p_date > billing.today() then raise exception 'La date de la dépense est dans le futur.'; end if;
  if p_vat_amount > 0 and p_category in ('transport', 'lodging', 'mileage') then raise exception 'La TVA du transport de personnes, de l''hébergement des salariés et des kilomètres ne se récupère pas.'; end if;
  if p_vat_amount > round(v_amount / 6, 2) + 0.01 then raise exception 'La TVA dépasse 20 %% du montant hors taxes.'; end if;
  if v_mileage then
    perform 1 from hr.employees where id = v_me for update;  -- one trip at a time: each depends on the distance before it
    v := private.own_vehicle(p_tenant, v_me, p_vehicle);
  end if;
  if p_id is null then
    insert into finance.expenses (tenant_id, employee_id, expense_date, category, description, amount, status) values (p_tenant, v_me, p_date, p_category, p_description, 1, 'draft') returning id into v_id;
  else
    select status into v_status from finance.expenses where tenant_id = p_tenant and employee_id = v_me and id = p_id for update;
    if v_status is null then raise exception 'Dépense introuvable.' using errcode = 'P0002'; end if;
    if v_status not in ('draft', 'rejected') then raise exception 'Cette dépense est déjà envoyée.'; end if;
  end if;
  if v_mileage then v_amount := private.mileage_amount(v, p_date, p_distance_km, v_id); end if;
  if p_date < billing.today() - private.setting_number(p_tenant, 'expenses.max_age_days')::int then raise exception 'Cette dépense est trop ancienne.'; end if;
  if p_submit and not v_mileage and private.setting_on(p_tenant, 'expenses.receipt_required') and v_amount >= private.setting_number(p_tenant, 'expenses.receipt_from')
    and not exists (select 1 from finance.expenses x join documents.records d on d.id = x.receipt_document_id and d.current_version > 0 where x.id = v_id) then
    raise exception 'Ajoutez le justificatif avant d''envoyer cette dépense.';
  end if;
  update finance.expenses set expense_date = p_date, category = p_category, description = p_description, amount = v_amount, vat_amount = coalesce(p_vat_amount, 0),
    vehicle_id = case when v_mileage then p_vehicle end, distance_km = case when v_mileage then p_distance_km end, status = case when p_submit then 'submitted' else 'draft' end where id = v_id;
  if p_submit then perform private.log(p_tenant, p_actor, 'expense.submitted', 'expense', v_id, jsonb_build_object('amount', v_amount)); end if;
  return v_id;
end $$;

-- What the company gets back: nothing when it does not charge VAT, a part for fuel.
create function private.expense_vat(x finance.expenses) returns numeric language sql stable set search_path = '' as $$
  select case when x.vat_amount = 0 or coalesce((select p.vat_exempt from hr.employees e join billing.company_profiles p on p.entity_id = e.entity_id where e.id = x.employee_id), false) then 0
    when x.category = 'fuel' then round(x.vat_amount * private.setting_number(x.tenant_id, 'expenses.fuel_vat_share') / 100, 2) else x.vat_amount end
$$;

select pg_temp.patch('hr.expense_overview'::regproc, '''me'', v_me,', '''me'', v_me, ''mileage_rate'', private.setting_number(p_tenant, ''expenses.mileage_rate''),
    ''vehicles'', (select coalesce(jsonb_agg(to_jsonb(v) - ''tenant_id'' - ''employee_id'' - ''created_at'' order by v.name), ''[]'') from hr.vehicles v where v.tenant_id = p_tenant and v.employee_id = v_me),',
  '''amount'', x.amount,', '''amount'', x.amount, ''vat_amount'', x.vat_amount, ''recovered_vat'', private.expense_vat(x), ''vehicle_id'', x.vehicle_id, ''distance_km'', x.distance_km,
      ''vehicle'', (select v.name || '', '' || case v.kind when ''moped'' then ''cyclomoteur'' else v.power || '' CV'' end || case when v.is_electric then '', électrique'' else '''' end from hr.vehicles v where v.id = x.vehicle_id),');
select pg_temp.patch('private.accounting_events'::regproc, 'select x.*, e.employee_number as aux', 'select x.*, private.expense_vat(x) as vat, e.employee_number as aux',
  'when ''mileage'' then ''625100'' when ''supplies'' then ''606000''', 'when ''mileage'' then ''625100'' when ''toll'' then ''625100'' when ''supplies'' then ''606000'' when ''fuel'' then ''606000''',
  'else ''625600'' end, amount, 0),
      private.line(''428600'', 0, amount, aux, who, id))', 'else ''625600'' end, amount - vat, 0),
      private.line(''428600'', 0, amount, aux, who, id)) || case when vat > 0 then jsonb_build_array(private.line(''445660'', vat, 0)) else ''[]'' end');
do $$ declare v text := pg_get_viewdef('reports.src_expenses'::regclass); begin
  if position('''transport''::text THEN ''Transport''::text' in v) = 0 then raise exception 'reports.src_expenses has changed'; end if;
  execute 'create or replace view reports.src_expenses with (security_invoker = true) as ' || replace(v, '''transport''::text THEN ''Transport''::text', '''transport''::text THEN ''Transport''::text WHEN ''fuel''::text THEN ''Carburant''::text WHEN ''toll''::text THEN ''Péage et stationnement''::text');
end $$;

update reports.fields set choices = array['Transport', 'Repas', 'Hébergement', 'Fournitures', 'Carburant', 'Péage et stationnement', 'Frais kilométriques', 'Autre'] where source = 'expenses' and key = 'category';

-- 2. Calendar of absences

create function hr.leave_calendar(p_tenant uuid, p_actor uuid, p_month date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me hr.employees; v_from date := date_trunc('month', p_month); v_to date := date_trunc('month', p_month) + interval '1 month - 1 day'; v_team boolean := private.setting_on(p_tenant, 'leave.team_calendar');
begin
  perform private.require_member(p_tenant, p_actor);
  select * into me from hr.employees where tenant_id = p_tenant and user_id = p_actor;
  return jsonb_build_object('month', v_from, 'holidays', (select coalesce(jsonb_agg(d::date), '[]') from generate_series(v_from, v_to, interval '1 day') d where hr.is_public_holiday(d::date)),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', private.employee_name(e), 'absences', (
          select coalesce(jsonb_agg(jsonb_build_object('start_date', r.start_date, 'end_date', r.end_date, 'starts_at_noon', r.starts_at_noon, 'ends_at_noon', r.ends_at_noon, 'status', r.status,
              'type', case when x.full_view then t.name end) order by r.start_date), '[]')
          from hr.leave_requests r join hr.leave_types t on t.id = r.leave_type_id where r.employee_id = e.id and r.start_date <= v_to and r.end_date >= v_from and (r.status = 'approved' or x.full_view and r.status = 'submitted')))
        order by e.id is distinct from me.id, e.last_name, e.first_name), '[]')
      from hr.employees e cross join lateral (select e.id is not distinct from me.id or private.can_decide(p_tenant, p_actor, e.id, 'hr.leave.approve') or private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id) as full_view) x
      where e.tenant_id = p_tenant and e.status in ('active', 'on_leave')
        and (x.full_view or v_team and me.id is not null and (e.department_id = me.department_id or e.manager_id = me.manager_id or e.id = me.manager_id or e.manager_id = me.id))));
end $$;

-- 3. Approvals handed over during an absence

create table workflow.delegations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  from_user_id uuid not null references auth.users(id) on delete cascade,
  to_user_id uuid not null references auth.users(id) on delete cascade,
  starts_on date not null,
  ends_on date not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  cancelled_at timestamptz,
  check (ends_on >= starts_on), check (from_user_id <> to_user_id)
);
create index on workflow.delegations (tenant_id, to_user_id) where cancelled_at is null;
create index on workflow.delegations (tenant_id, from_user_id) where cancelled_at is null;
create index on workflow.delegations (from_user_id);
create index on workflow.delegations (to_user_id);
create index on workflow.delegations (created_by);
alter table workflow.delegations enable row level security;
revoke all on workflow.delegations from public, anon, authenticated;
alter table workflow.decisions add column for_user_id uuid references auth.users(id) on delete set null;
create index on workflow.decisions (for_user_id) where for_user_id is not null;

-- Those the person replaces today. Never further: a delegation does not pass from hand to hand.
create function private.replaces(p_tenant uuid, p_actor uuid) returns setof uuid language sql stable set search_path = '' as $$
  select d.from_user_id from workflow.delegations d where d.tenant_id = p_tenant and d.to_user_id = p_actor and d.cancelled_at is null and billing.today() between d.starts_on and d.ends_on
    and private.is_active_member(p_tenant, d.from_user_id)
$$;
create function private.replaced_by(p_tenant uuid, p_user uuid) returns setof uuid language sql stable set search_path = '' as $$
  select d.to_user_id from workflow.delegations d where d.tenant_id = p_tenant and d.from_user_id = p_user and d.cancelled_at is null and billing.today() between d.starts_on and d.ends_on
    and private.is_active_member(p_tenant, d.to_user_id)
$$;

alter function private.circuit_approvers(workflow.requests) rename to circuit_holders;
create function private.circuit_approvers(r workflow.requests) returns setof uuid language sql stable security definer set search_path = '' as $$
  select h from private.circuit_holders(r) h
  union select d from private.circuit_holders(r) h cross join lateral private.replaced_by(r.tenant_id, h) d where d is distinct from r.author_id
$$;
alter function private.can_decide(uuid, uuid, uuid, text) rename to decides_directly;
create function private.can_decide(p_tenant uuid, p_actor uuid, p_employee uuid, p_permission text) returns boolean language sql stable set search_path = '' as $$
  select private.decides_directly(p_tenant, p_actor, p_employee, p_permission) or exists (select 1 from private.replaces(p_tenant, p_actor) f
    where private.decides_directly(p_tenant, f, p_employee, p_permission) and not exists (select 1 from hr.employees e where e.id = p_employee and e.user_id in (f, p_actor)))
$$;
alter function private.can_approve_purchase(uuid, uuid, uuid, uuid) rename to approves_directly;
create function private.can_approve_purchase(p_tenant uuid, p_actor uuid, p_entity uuid, p_author uuid) returns boolean language sql stable set search_path = '' as $$
  select private.approves_directly(p_tenant, p_actor, p_entity, p_author) or (p_author is distinct from p_actor and private.has_permission(p_tenant, p_actor, 'procurement.read', p_entity)
    and exists (select 1 from private.replaces(p_tenant, p_actor) f where private.approves_directly(p_tenant, f, p_entity, p_author)))
$$;
select pg_temp.patch('procurement.decide_order'::regproc, 'perform private.require_right(p_tenant, p_actor, ''procurement.approve'', ''procurement'', o.entity_id);',
  'perform private.require_right(p_tenant, p_actor, ''procurement.read'', ''procurement'', o.entity_id);
  if not private.can_approve_purchase(p_tenant, p_actor, o.entity_id, null) then raise exception ''not_authorized'' using errcode = ''42501''; end if;');
select pg_temp.patch('procurement.decide_invoice'::regproc, 'p_id, ''procurement.approve'');
begin', 'p_id, ''procurement.read'');
begin
  if not private.can_approve_purchase(p_tenant, p_actor, i.entity_id, null) then raise exception ''not_authorized'' using errcode = ''42501''; end if;');
select pg_temp.patch('private.notify_decider'::regproc, 'perform private.notify(p_tenant, v_manager, p_tab, p_title, p_detail);', 'perform private.notify(p_tenant, v_manager, p_tab, p_title, p_detail);
    perform private.notify(p_tenant, u, p_tab, p_title, p_detail) from private.replaced_by(p_tenant, v_manager) u where u is distinct from e.user_id;');
select pg_temp.patch('workflow.decide'::regproc, 'step_name, user_id, approved, comment) values (p_tenant, r.id, r.step, r.steps -> (r.step - 1) ->> ''name'', p_actor, p_approved, p_comment);',
  'step_name, user_id, for_user_id, approved, comment) values (p_tenant, r.id, r.step, r.steps -> (r.step - 1) ->> ''name'', p_actor,
    case when p_actor not in (select private.circuit_holders(r)) then (select h from private.circuit_holders(r) h where h in (select private.replaces(p_tenant, p_actor)) limit 1) end, p_approved, p_comment);');
select pg_temp.patch('private.request_json'::regproc, '''person'', private.email_of(d.user_id),', '''person'', private.email_of(d.user_id), ''for'', private.email_of(d.for_user_id),');

create function workflow.save_delegation(p_tenant uuid, p_actor uuid, p_from uuid, p_to uuid, p_starts_on date, p_ends_on date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_from uuid := coalesce(p_from, p_actor); v_id uuid;
begin
  perform private.require_member(p_tenant, p_actor, 'workflows');
  if v_from <> p_actor and not private.has_permission(p_tenant, p_actor, 'workflow.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  if not private.is_active_member(p_tenant, v_from) or not private.is_active_member(p_tenant, p_to) or private.is_api_key(v_from) or private.is_api_key(p_to) then raise exception 'Personne introuvable.' using errcode = 'P0002'; end if;
  if v_from = p_to then raise exception 'Choisissez deux personnes différentes.'; end if;
  if p_ends_on < p_starts_on or p_ends_on < billing.today() then raise exception 'Cette période est terminée ou mal écrite.'; end if;
  if p_ends_on > p_starts_on + 366 then raise exception 'Un remplacement dure un an au maximum.'; end if;
  perform pg_advisory_xact_lock(hashtext('delegation:' || v_from));
  if exists (select 1 from workflow.delegations where tenant_id = p_tenant and from_user_id = v_from and cancelled_at is null and daterange(starts_on, ends_on, '[]') && daterange(p_starts_on, p_ends_on, '[]')) then
    raise exception 'Un remplacement est déjà prévu sur cette période.';
  end if;
  insert into workflow.delegations (tenant_id, from_user_id, to_user_id, starts_on, ends_on, created_by) values (p_tenant, v_from, p_to, p_starts_on, p_ends_on, p_actor) returning id into v_id;
  perform private.log(p_tenant, p_actor, 'delegation.saved', 'delegation', v_id, jsonb_build_object('name', private.email_of(v_from), 'to', private.email_of(p_to)));
  perform private.notify(p_tenant, u, 'approvals', private.email_of(p_to) || ' remplace ' || private.email_of(v_from) || ' pour les validations', 'Du ' || private.day(p_starts_on) || ' au ' || private.day(p_ends_on))
    from unnest(array[v_from, p_to]) u where u <> p_actor;
  return v_id;
end $$;
create function workflow.cancel_delegation(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d workflow.delegations;
begin
  perform private.require_member(p_tenant, p_actor);
  update workflow.delegations set cancelled_at = now() where tenant_id = p_tenant and id = p_id and cancelled_at is null
    and (p_actor in (from_user_id, to_user_id) or private.has_permission(p_tenant, p_actor, 'workflow.manage')) returning * into d;
  if d.id is null then raise exception 'Remplacement introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'delegation.cancelled', 'delegation', p_id, jsonb_build_object('name', private.email_of(d.from_user_id), 'to', private.email_of(d.to_user_id)));
end $$;
create function workflow.list_delegations(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_all boolean := private.has_permission(p_tenant, p_actor, 'workflow.manage');
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', p_actor, 'manages', v_all,
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'name', coalesce(nullif(p.full_name, ''), private.email_of(m.user_id))) order by coalesce(nullif(p.full_name, ''), private.email_of(m.user_id))), '[]')
      from iam.tenant_memberships m left join iam.profiles p on p.user_id = m.user_id where m.tenant_id = p_tenant and m.status = 'active' and not private.is_api_key(m.user_id)),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'from', d.from_user_id, 'to', d.to_user_id, 'starts_on', d.starts_on, 'ends_on', d.ends_on) order by d.starts_on), '[]')
      from workflow.delegations d where d.tenant_id = p_tenant and d.cancelled_at is null and d.ends_on >= billing.today() and (v_all or p_actor in (d.from_user_id, d.to_user_id))));
end $$;

-- 4. A contract whose file everyone signed is signed.

create function private.contract_signed(r documents.signature_requests) returns void language plpgsql set search_path = '' as $$
declare c hr.employee_contracts; e hr.employees;
begin
  select * into c from hr.employee_contracts where tenant_id = r.tenant_id and document_id = r.document_id and status = 'draft' for update;
  if c.id is null then return; end if;
  select * into e from hr.employees where id = c.employee_id;
  begin
    perform private.check_contract_overlap(c.id);
    update hr.employee_contracts set status = 'active', updated_at = now() where id = c.id;
    perform private.log(r.tenant_id, r.created_by, 'contract.signed', 'contract', c.id, jsonb_build_object('name', private.employee_name(e), 'type', c.contract_type));
    perform private.notify_holders(r.tenant_id, 'hr.contract.manage', e.entity_id, null, 'contracts', 'Contrat signé : ' || private.employee_name(e), 'Tous les signataires ont signé.', 'contract_signed:' || c.id);
  exception when raise_exception then  -- the signature itself stands
    perform private.notify_holders(r.tenant_id, 'hr.contract.manage', e.entity_id, null, 'contracts', 'Contrat signé, à vérifier : ' || private.employee_name(e), sqlerrm, 'contract_signed:' || c.id);
  end;
end $$;
select pg_temp.patch('documents.finish_seal'::regproc, 'perform private.signature_event(r, ''document.signature_completed'', null);', 'perform private.signature_event(r, ''document.signature_completed'', null);
  perform private.contract_signed(r);');

revoke all on function private.mileage_scale(hr.vehicles, integer, numeric), private.mileage_amount(hr.vehicles, date, numeric, uuid), private.own_vehicle(uuid, uuid, uuid), private.expense_vat(finance.expenses),
  private.replaces(uuid, uuid), private.replaced_by(uuid, uuid), private.circuit_approvers(workflow.requests), private.can_decide(uuid, uuid, uuid, text), private.can_approve_purchase(uuid, uuid, uuid, uuid),
  private.contract_signed(documents.signature_requests), hr.mileage_amount(uuid, uuid, uuid, date, numeric, uuid), hr.save_vehicle(uuid, uuid, uuid, text, text, integer, boolean, boolean),
  hr.save_expense(uuid, uuid, uuid, date, text, text, numeric, numeric, uuid, numeric, boolean), hr.leave_calendar(uuid, uuid, date), workflow.save_delegation(uuid, uuid, uuid, uuid, date, date),
  workflow.cancel_delegation(uuid, uuid, uuid), workflow.list_delegations(uuid, uuid) from public, anon, authenticated;
grant execute on function hr.mileage_amount(uuid, uuid, uuid, date, numeric, uuid), hr.save_vehicle(uuid, uuid, uuid, text, text, integer, boolean, boolean),
  hr.save_expense(uuid, uuid, uuid, date, text, text, numeric, numeric, uuid, numeric, boolean), hr.leave_calendar(uuid, uuid, date), workflow.save_delegation(uuid, uuid, uuid, uuid, date, date),
  workflow.cancel_delegation(uuid, uuid, uuid), workflow.list_delegations(uuid, uuid) to service_role;
