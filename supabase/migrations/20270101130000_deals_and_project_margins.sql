-- A deal is won when its quote is accepted, possible duplicates are shown, a project knows what it costs and earns, and can be copied.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('crm.win_on_accept', 'tenant', 'Commerce', 1, 'Gagner l''affaire quand son devis est accepté', 'Le montant de l''affaire devient celui du devis.', 'boolean', 'true', null, null),
  ('projects.hour_cost', 'tenant', 'Projets', 1, 'Coût moyen d''une heure de travail (€)', '0 : le temps passé ne compte pas dans le coût des projets.', 'amount', '0', 0, 1000),
  ('projects.cost_from_salaries', 'tenant', 'Projets', 2, 'Calculer le coût du temps avec les salaires', 'Attention : un chef de projet peut alors deviner le salaire d''une personne. Sans salaire enregistré, le coût moyen sert.', 'boolean', 'false', null, null),
  ('projects.charges_rate', 'tenant', 'Projets', 3, 'Cotisations de l''employeur (% du brut)', 'Sert au calcul avec les salaires. Demandez ce taux à la personne qui fait votre paie.', 'integer', '42', 0, 100);

-- 1. Won deals

create function private.on_quote_accepted() returns trigger language plpgsql security definer set search_path = '' as $$
declare o crm.opportunities; v_owner uuid;
begin
  if not private.setting_on(new.tenant_id, 'crm.win_on_accept') then return null; end if;
  select * into o from crm.opportunities where id = new.opportunity_id and closed_at is null for update;
  if o.id is null then return null; end if;
  update crm.opportunities set stage = 'won', probability = 100, closed_at = now(), lost_reason = '', expected_value = new.total_ht where id = o.id;
  perform private.log(new.tenant_id, null, 'opportunity.won', 'opportunity', o.id, jsonb_build_object('name', o.name, 'amount', new.total_ht, 'quote', new.number));
  v_owner := o.owner_user_id;
  if private.is_active_member(new.tenant_id, v_owner) then
    perform private.notify(new.tenant_id, v_owner, 'opportunities', 'Affaire gagnée : ' || o.name, 'Le devis ' || new.number || ' est accepté, ' || private.euros(new.total_ht) || ' HT.', null, o.id);
  end if;
  return null;
end $$;
create trigger win_opportunity after update of status on billing.documents for each row
  when (new.kind = 'quote' and new.status = 'accepted' and old.status <> 'accepted' and new.opportunity_id is not null) execute function private.on_quote_accepted();

-- 2. Possible duplicates

-- "S.A.R.L. Café Zoé" and "cafe zoe" are the same company.
create function private.name_key(p_name text) returns text language sql immutable set search_path = '' as $$
  select regexp_replace(regexp_replace(' ' || regexp_replace(translate(lower(p_name), 'àâäáãéèêëíìîïóòôöõúùûüçñ.''’', 'aaaaaeeeeiiiiooooouuuucn'), '[^a-z0-9]+', ' ', 'g') || ' ',
    '( (sarl|sas|sasu|eurl|sa|sci|snc|scop|ei|eirl|selarl|societe|ste|ets|etablissements|entreprise))+(?= )', '', 'g'), ' ', '', 'g')
$$;
create function private.phone_key(p_phone text) returns text language sql immutable set search_path = '' as $$
  select case when length(d) >= 9 then right(d, 9) else '' end from (select regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') as d) x
$$;
create function crm.find_duplicates(p_tenant uuid, p_actor uuid, p_name text, p_email text, p_phone text, p_siren text, p_except uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_name text := private.name_key(p_name); v_email text := lower(btrim(p_email)); v_phone text := private.phone_key(p_phone); v_siren text := left(regexp_replace(p_siren, '\D', '', 'g'), 9);
  v_crm boolean := private.has_permission_somewhere(p_tenant, p_actor, 'crm.read');
begin
  perform private.require_member(p_tenant, p_actor);
  if not v_crm and not private.has_permission_somewhere(p_tenant, p_actor, 'finance.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(x) - 'rank' order by x.rank, x.name), '[]') from (
    select 1 as rank, 'customer' as kind, c.id, c.name, c.city as detail, c.archived, array_remove(array[
        case when v_siren <> '' and c.siren = v_siren then 'même SIREN' end, case when length(v_name) >= 3 and private.name_key(c.name) = v_name then 'même nom' end,
        case when v_email <> '' and (lower(c.email) = v_email or exists (select 1 from crm.contacts k where k.customer_id = c.id and lower(k.email) = v_email)) then 'même e-mail' end,
        case when v_phone <> '' and private.phone_key(c.phone) = v_phone then 'même téléphone' end], null) as why
      from billing.customers c where c.tenant_id = p_tenant and c.id is distinct from p_except
    union all select 2, 'lead', l.id, l.company_name, coalesce(l.contact_name, ''), false, array_remove(array[
        case when length(v_name) >= 3 and private.name_key(l.company_name) = v_name then 'même nom' end, case when v_email <> '' and lower(l.email) = v_email then 'même e-mail' end,
        case when v_phone <> '' and private.phone_key(l.phone) = v_phone then 'même téléphone' end], null)
      from crm.leads l where v_crm and l.tenant_id = p_tenant and l.id is distinct from p_except and l.status <> 'converted'
    order by 1, 4) x where cardinality(x.why) > 0 limit 10);
end $$;

-- 3. What belongs to a project

-- A table of its own: an issued invoice never changes, but it can be put in a project later.
create table projects.links (
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  kind text not null check (kind in ('document', 'supplier_invoice', 'purchase_order', 'expense')),
  subject_id uuid not null,
  project_id uuid not null,
  primary key (kind, subject_id),
  foreign key (tenant_id, project_id) references projects.projects (tenant_id, id) on delete cascade
);
create index on projects.links (tenant_id, project_id);
alter table projects.links enable row level security;
revoke all on projects.links from public, anon, authenticated;

-- An invoice follows its quote, a credit note its invoice, a supplier invoice its order.
create function private.inherit_project() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'documents' then
    insert into projects.links select tenant_id, 'document', new.id, project_id from projects.links where kind = 'document' and subject_id = new.source_id on conflict do nothing;
  else
    insert into projects.links select tenant_id, 'supplier_invoice', new.id, project_id from projects.links where kind = 'purchase_order' and subject_id = new.purchase_order_id on conflict do nothing;
  end if;
  return null;
end $$;
create trigger inherit_project after insert on billing.documents for each row when (new.source_id is not null) execute function private.inherit_project();
create trigger inherit_project after insert or update of purchase_order_id on procurement.supplier_invoices for each row when (new.purchase_order_id is not null) execute function private.inherit_project();

-- The entity and customer of a document, and whether this person may change or see its project.
create function private.link_subject(p_tenant uuid, p_actor uuid, p_kind text, p_id uuid, out entity_id uuid, out customer_id uuid, out can_change boolean, out can_see boolean) language plpgsql stable set search_path = '' as $$
declare v_owner boolean := false;
begin
  case p_kind
    when 'document' then select d.entity_id, d.customer_id into entity_id, customer_id from billing.documents d where d.tenant_id = p_tenant and d.id = p_id;
    when 'supplier_invoice' then select i.entity_id into entity_id from procurement.supplier_invoices i where i.tenant_id = p_tenant and i.id = p_id;
    when 'purchase_order' then select o.entity_id into entity_id from procurement.purchase_orders o where o.tenant_id = p_tenant and o.id = p_id;
    when 'expense' then select e.entity_id, e.user_id is not distinct from p_actor into entity_id, v_owner from finance.expenses x join hr.employees e on e.id = x.employee_id where x.tenant_id = p_tenant and x.id = p_id;
  end case;
  can_change := entity_id is not null and (v_owner and private.is_active_member(p_tenant, p_actor) or private.has_permission(p_tenant, p_actor, 'finance.manage', entity_id)
    or p_kind in ('supplier_invoice', 'purchase_order') and private.has_permission(p_tenant, p_actor, 'procurement.manage', entity_id));
  can_see := can_change or entity_id is not null and private.has_permission(p_tenant, p_actor, case when p_kind in ('document', 'expense') then 'finance.read' else 'procurement.read' end, entity_id);
end $$;

create function projects.get_link(p_tenant uuid, p_actor uuid, p_kind text, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s record; v_project uuid;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into s from private.link_subject(p_tenant, p_actor, p_kind, p_id);
  if not s.can_see then raise exception 'not_found' using errcode = 'P0002'; end if;
  select project_id into v_project from projects.links where kind = p_kind and subject_id = p_id;
  return jsonb_build_object('project_id', v_project, 'can_change', s.can_change and private.tenant_has_feature(p_tenant, 'projects'),
    'projects', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.code || ' ' || p.name) order by p.code), '[]') from projects.projects p
      where p.tenant_id = p_tenant and (p.id = v_project or s.can_change and p.entity_id = s.entity_id and p.status not in ('completed', 'cancelled')
        and (p_kind <> 'document' or p.customer_id is null or p.customer_id = s.customer_id)
        and (p_kind <> 'expense' or private.can_see_project(p_actor, p) or private.has_permission(p_tenant, p_actor, 'finance.manage', p.entity_id)))));
end $$;

create function projects.set_link(p_tenant uuid, p_actor uuid, p_kind text, p_id uuid, p_project uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s record; v_choices jsonb; v_name text;
begin
  perform private.require_member(p_tenant, p_actor, 'projects');
  select * into s from private.link_subject(p_tenant, p_actor, p_kind, p_id);
  if not s.can_see then raise exception 'not_found' using errcode = 'P0002'; end if;
  if not s.can_change then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p_project is null then
    delete from projects.links where kind = p_kind and subject_id = p_id;
  else
    v_choices := projects.get_link(p_tenant, p_actor, p_kind, p_id) -> 'projects';
    select x ->> 'name' into v_name from jsonb_array_elements(v_choices) x where x ->> 'id' = p_project::text;
    if v_name is null then raise exception 'Choisissez un projet ouvert de la même société et du même client.'; end if;
    insert into projects.links values (p_tenant, p_kind, p_id, p_project) on conflict (kind, subject_id) do update set project_id = excluded.project_id;
    -- What already comes from it follows, unless it has a project.
    if p_kind = 'document' then
      insert into projects.links with recursive below as (select id from billing.documents where source_id = p_id union select d.id from billing.documents d join below b on d.source_id = b.id)
        select p_tenant, 'document', id, p_project from below on conflict do nothing;
    elsif p_kind = 'purchase_order' then
      insert into projects.links select p_tenant, 'supplier_invoice', id, p_project from procurement.supplier_invoices where purchase_order_id = p_id on conflict do nothing;
    end if;
  end if;
  perform private.log(p_tenant, p_actor, 'project.linked', p_kind, p_id, jsonb_build_object('name', v_name));
end $$;

-- The quotes and invoices of a deal go with the project made from it.
create function private.on_project_opportunity() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into projects.links with recursive found as (select id from billing.documents where opportunity_id = new.opportunity_id union select d.id from billing.documents d join found f on d.source_id = f.id)
    select new.tenant_id, 'document', id, new.id from found on conflict do nothing;
  return null;
end $$;
create trigger link_opportunity after insert or update of opportunity_id on projects.projects for each row when (new.opportunity_id is not null) execute function private.on_project_opportunity();

-- 4. Costs and margin

create function private.hour_cost(p_employee uuid, p_date date) returns numeric language sql stable set search_path = '' as $$
  select case when private.setting_on(e.tenant_id, 'projects.cost_from_salaries') then coalesce(
      (select h.base_salary * (1 + private.setting_number(e.tenant_id, 'projects.charges_rate') / 100) * 12 / 52 / coalesce(nullif(
          (select c.weekly_hours from hr.employee_contracts c where c.employee_id = e.id and c.status <> 'draft' and c.start_date <= p_date order by c.start_date desc limit 1), 0), 35)
        from hr.compensation_history h where h.employee_id = e.id and h.effective_from <= p_date order by h.effective_from desc limit 1),
      private.setting_number(e.tenant_id, 'projects.hour_cost')) else private.setting_number(e.tenant_id, 'projects.hour_cost') end
  from hr.employees e where e.id = p_employee
$$;

-- Before tax. A company that does not charge VAT bears it on what it buys.
create function private.project_money(p projects.projects) returns jsonb language sql stable set search_path = '' as $$
  with exempt as (select coalesce((select vat_exempt from billing.company_profiles where entity_id = p.entity_id), false) as yes),
  billed as (select coalesce(sum(case d.kind when 'invoice' then d.total_ht else -d.total_ht end), 0) as v from projects.links l join billing.documents d on d.id = l.subject_id
    where l.project_id = p.id and l.kind = 'document' and d.kind in ('invoice', 'credit_note') and d.status <> 'draft'),
  bought as (select coalesce(sum((case i.kind when 'invoice' then 1 else -1 end) * case when x.yes then i.total else i.total_ht end), 0) as v
    from projects.links l join procurement.supplier_invoices i on i.id = l.subject_id cross join exempt x where l.project_id = p.id and l.kind = 'supplier_invoice' and i.status in ('approved', 'paid')),
  ordered as (select coalesce(sum(greatest(0, case when x.yes then o.total else o.total_ht end - coalesce((select sum((case i.kind when 'invoice' then 1 else -1 end) * case when x.yes then i.total else i.total_ht end)
      from procurement.supplier_invoices i where i.purchase_order_id = o.id and i.status in ('approved', 'paid')), 0))), 0) as v
    from projects.links l join procurement.purchase_orders o on o.id = l.subject_id cross join exempt x where l.project_id = p.id and l.kind = 'purchase_order' and o.status in ('approved', 'ordered', 'partially_received', 'received')),
  spent as (select coalesce(sum(x.amount - private.expense_vat(x)), 0) as v from projects.links l join finance.expenses x on x.id = l.subject_id where l.project_id = p.id and l.kind = 'expense' and x.status in ('approved', 'reimbursed')),
  worked as (select coalesce(round(sum(t.hours * private.hour_cost(s.employee_id, t.work_date)), 2), 0) as v from time_tracking.time_entries t join time_tracking.timesheets s on s.id = t.timesheet_id
    where t.tenant_id = p.tenant_id and t.project_id = p.id and s.status = 'approved')
  select jsonb_build_object('billed', billed.v, 'purchases', bought.v, 'committed', ordered.v, 'expenses', spent.v, 'time', worked.v, 'cost', bought.v + spent.v + worked.v, 'margin', billed.v - bought.v - spent.v - worked.v)
  from billed, bought, ordered, spent, worked
$$;
create function private.sees_project_money(p_actor uuid, p projects.projects) returns boolean language sql stable set search_path = '' as $$
  select private.runs_project(p_actor, p) or private.can_see_project(p_actor, p) and private.has_permission(p.tenant_id, p_actor, 'finance.read', p.entity_id)
$$;
select pg_temp.patch('projects.get_project'::regproc, '''opportunity_id'', p.opportunity_id,', '''money'', case when private.sees_project_money(p_actor, p) then private.project_money(p)
      || jsonb_build_object(''time_counted'', private.setting_number(p_tenant, ''projects.hour_cost'') > 0 or private.setting_on(p_tenant, ''projects.cost_from_salaries'')) end,
    ''opportunity_id'', p.opportunity_id,');

create function projects.profitability(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'code', x.code, 'name', x.name, 'status', x.status, 'budget_amount', x.budget_amount) || private.project_money(x) order by x.created_at desc), '[]')
    from (select * from projects.projects p where p.tenant_id = p_tenant and private.sees_project_money(p_actor, p) order by p.created_at desc limit 200) x);
end $$;

-- 5. A project made from another one: same tasks, milestones and team, dates moved with the start.

create function projects.copy_project(p_tenant uuid, p_actor uuid, p_id uuid, p_code text, p_name text, p_customer uuid, p_start_date date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare p projects.projects := private.open_project(p_tenant, p_actor, p_id); v_id uuid; v_shift integer := coalesce(p_start_date - p.start_date, 0);
begin
  v_id := projects.save_project(p_tenant, p_actor, null, to_jsonb(p) || jsonb_build_object('code', p_code, 'name', p_name, 'customer_id', p_customer, 'status', 'planned', 'opportunity_id', null,
    'start_date', p_start_date, 'end_date', p.end_date + v_shift, 'manager_user_id', case when private.is_active_member(p_tenant, p.manager_user_id) then p.manager_user_id end,
    'team', (select coalesce(jsonb_agg(user_id), '[]') from projects.members where project_id = p_id and private.is_active_member(p_tenant, user_id))));
  insert into projects.milestones (tenant_id, project_id, name, due_on) select p_tenant, v_id, name, due_on + v_shift from projects.milestones where project_id = p_id;
  -- Nobody is given a task before the project starts: the manager hands them out.
  insert into projects.tasks (tenant_id, project_id, title, description, priority, due_at, milestone_id)
    select p_tenant, v_id, t.title, t.description, t.priority, t.due_at + v_shift, (select n.id from projects.milestones m join projects.milestones n on n.project_id = v_id and n.name = m.name and n.due_on = m.due_on + v_shift where m.id = t.milestone_id limit 1)
    from projects.tasks t where t.project_id = p_id order by t.created_at;
  return v_id;
end $$;

revoke all on function private.on_quote_accepted(), private.name_key(text), private.phone_key(text), crm.find_duplicates(uuid, uuid, text, text, text, text, uuid), private.inherit_project(),
  private.link_subject(uuid, uuid, text, uuid), projects.get_link(uuid, uuid, text, uuid), projects.set_link(uuid, uuid, text, uuid, uuid), private.on_project_opportunity(), private.hour_cost(uuid, date),
  private.project_money(projects.projects), private.sees_project_money(uuid, projects.projects), projects.profitability(uuid, uuid), projects.copy_project(uuid, uuid, uuid, text, text, uuid, date) from public, anon, authenticated;
grant execute on function crm.find_duplicates(uuid, uuid, text, text, text, text, uuid), projects.get_link(uuid, uuid, text, uuid), projects.set_link(uuid, uuid, text, uuid, uuid), projects.profitability(uuid, uuid),
  projects.copy_project(uuid, uuid, uuid, text, text, uuid, date) to service_role;
