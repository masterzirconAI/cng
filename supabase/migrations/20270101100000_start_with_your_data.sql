-- A company brings its own files: customers, products, suppliers, stock items, employees and leads.
-- Also: customers and products in the audit log, one's own name and telephone, and a search across the data.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

-- Customers and products

create function billing.save_customer(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r billing.customers := jsonb_populate_record(null::billing.customers, p_data);
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'finance.manage', 'finance');
  if p_id is null then
    insert into billing.customers (tenant_id, name) values (p_tenant, r.name) returning id into r.id;
  else
    r.id := p_id;
  end if;
  update billing.customers set kind = r.kind, name = r.name, email = r.email, phone = r.phone, siren = r.siren, vat_number = r.vat_number, address = r.address,
    postal_code = r.postal_code, city = r.city, country_code = r.country_code, delivery_address = r.delivery_address, einvoice_address = r.einvoice_address,
    payment_terms_days = r.payment_terms_days, archived = r.archived, updated_at = now()
  where tenant_id = p_tenant and id = r.id returning * into r;
  if not found then raise exception 'Client introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'customer.saved', 'customer', r.id, jsonb_build_object('name', r.name));
  return to_jsonb(r);
end $$;

create function billing.save_product(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r billing.products := jsonb_populate_record(null::billing.products, p_data);
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'finance.manage', 'finance');
  if p_id is null then
    insert into billing.products (tenant_id, name, unit_price) values (p_tenant, r.name, r.unit_price) returning id into r.id;
  else
    r.id := p_id;
  end if;
  update billing.products set name = r.name, item_kind = r.item_kind, unit = r.unit, unit_price = r.unit_price, vat_rate = r.vat_rate, archived = r.archived, updated_at = now()
  where tenant_id = p_tenant and id = r.id returning * into r;
  if not found then raise exception 'Produit introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'product.saved', 'product', r.id, jsonb_build_object('name', r.name));
  return to_jsonb(r);
end $$;

-- Files. `kind` is one of customers, products, suppliers, stock_items, employees, leads.

create function private.require_file_right(p_tenant uuid, p_actor uuid, p_kind text) returns void
language plpgsql stable set search_path = '' as $$
begin
  perform private.require_right_somewhere(p_tenant, p_actor,
    case p_kind when 'customers' then 'finance.manage' when 'products' then 'finance.manage' when 'suppliers' then 'procurement.manage'
      when 'stock_items' then 'inventory.manage' when 'employees' then 'hr.employee.manage' when 'leads' then 'crm.manage' end,
    case p_kind when 'customers' then 'finance' when 'products' then 'finance' when 'suppliers' then 'procurement'
      when 'stock_items' then 'inventory' when 'employees' then 'hr' when 'leads' then 'crm' end);
end $$;

create index idx_customers_name on billing.customers (tenant_id, lower(name));
create index idx_products_name on billing.products (tenant_id, lower(name));

-- A record with the names used by the forms, complete enough to be saved again.
create function private.file_record(p_kind text, p_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
begin
  return case p_kind
    when 'customers' then (select to_jsonb(x) from billing.customers x where id = p_id)
    when 'products' then (select to_jsonb(x) from billing.products x where id = p_id)
    when 'suppliers' then (select to_jsonb(x) || jsonb_build_object('name', legal_name, 'address', coalesce(x.address ->> 'line', ''), 'postal_code', coalesce(x.address ->> 'postal_code', ''),
      'city', coalesce(x.address ->> 'city', ''), 'vat_number', coalesce(x.vat_number, '')) from procurement.suppliers x where id = p_id)
    when 'stock_items' then (select to_jsonb(x) || jsonb_build_object('unit', unit_of_measure) from inventory.products x where id = p_id)
    when 'employees' then (select to_jsonb(x) || jsonb_build_object('department', (select code from core.departments where id = x.department_id),
      'manager', (select employee_number from hr.employees where id = x.manager_id)) from hr.employees x where id = p_id)
    when 'leads' then (select to_jsonb(x) from crm.leads x where id = p_id)
  end;
end $$;

-- The record a line speaks about, if the company already has it.
create function private.file_match(p_tenant uuid, p_kind text, d jsonb) returns uuid
language plpgsql stable set search_path = '' as $$
declare v uuid;
begin
  case p_kind
    when 'customers' then
      if d ->> 'siren' <> '' then select id into v from billing.customers where tenant_id = p_tenant and siren = d ->> 'siren' order by archived, created_at limit 1; end if;
      if v is null then  -- two companies may share a name, not a SIREN
        select id into v from billing.customers where tenant_id = p_tenant and lower(name) = lower(d ->> 'name') and (siren = '' or d ->> 'siren' = '') order by archived, created_at limit 1;
      end if;
    when 'products' then select id into v from billing.products where tenant_id = p_tenant and lower(name) = lower(d ->> 'name') order by archived, created_at limit 1;
    when 'suppliers' then select id into v from procurement.suppliers where tenant_id = p_tenant and code = d ->> 'code';
    when 'stock_items' then select id into v from inventory.products where tenant_id = p_tenant and sku = d ->> 'sku';
    when 'employees' then select id into v from hr.employees where tenant_id = p_tenant and employee_number = d ->> 'employee_number';
    when 'leads' then select id into v from crm.leads where tenant_id = p_tenant and lower(company_name) = lower(d ->> 'company_name')
      and (coalesce(email, '') = coalesce(d ->> 'email', '') or email is null or d ->> 'email' is null) order by created_at limit 1;
  end case;
  return v;
end $$;

-- Each line: {line, data: every field with its default value, given: the fields filled in the file}.
-- A wrong line is reported and left out. Without p_confirm, everything is checked and nothing is kept.
create function core.import_file(p_tenant uuid, p_actor uuid, p_kind text, p_entity uuid, p_rows jsonb, p_update boolean, p_confirm boolean) returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '60s' as $$
declare x record; d jsonb; v_id uuid; v_ref uuid; v_created integer := 0; v_updated integer := 0; v_known integer := 0; v_errors jsonb := '[]';
begin
  perform private.require_file_right(p_tenant, p_actor, p_kind);
  if jsonb_array_length(p_rows) > 2000 then raise exception 'Un fichier ne peut pas dépasser 2 000 lignes.'; end if;
  begin
    for x in select (r ->> 'line')::integer as line, r -> 'data' as data, r -> 'given' as given from jsonb_array_elements(p_rows) with ordinality as a (r, n) order by n loop
      begin
        v_id := private.file_match(p_tenant, p_kind, x.data);
        if v_id is not null and not p_update then v_known := v_known + 1; continue; end if;
        d := x.data;
        if v_id is not null then  -- an empty cell changes nothing
          d := private.file_record(p_kind, v_id) || (select coalesce(jsonb_object_agg(key, value), '{}') from jsonb_each(x.data) where x.given ? key);
        elsif p_kind = 'employees' then
          d := d || jsonb_build_object('entity_id', p_entity);
        elsif p_kind = 'leads' then
          d := d || jsonb_build_object('owner_user_id', p_actor);
        end if;
        if p_kind = 'employees' then
          if x.given ? 'department' then
            select id into v_ref from core.departments where tenant_id = p_tenant and lower(d ->> 'department') in (lower(code), lower(name)) order by code limit 1;
            if not found then raise exception 'Le service « % » n''existe pas. Créez-le d''abord.', d ->> 'department'; end if;
            d := d || jsonb_build_object('department_id', v_ref);
          end if;
          if x.given ? 'manager' then
            select id into v_ref from hr.employees where tenant_id = p_tenant and employee_number = d ->> 'manager';
            if not found then raise exception 'Le responsable « % » est introuvable. Placez sa ligne avant celle-ci.', d ->> 'manager'; end if;
            d := d || jsonb_build_object('manager_id', v_ref);
          end if;
        end if;
        case p_kind
          when 'customers' then perform billing.save_customer(p_tenant, p_actor, v_id, d);
          when 'products' then perform billing.save_product(p_tenant, p_actor, v_id, d);
          when 'suppliers' then perform procurement.save_supplier(p_tenant, p_actor, v_id, d);
          when 'stock_items' then perform inventory.save_product(p_tenant, p_actor, v_id, d ->> 'sku', d ->> 'name', d ->> 'unit', (d ->> 'min_quantity')::numeric, (d ->> 'is_active')::boolean);
          when 'employees' then perform hr.save_employee(p_tenant, p_actor, v_id, d);
          when 'leads' then perform crm.save_lead(p_tenant, p_actor, v_id, d);
        end case;
        if v_id is null then v_created := v_created + 1; else v_updated := v_updated + 1; end if;
      exception when raise_exception or no_data_found then
        v_errors := v_errors || jsonb_build_object('line', x.line, 'message', sqlerrm);
      when insufficient_privilege then
        v_errors := v_errors || jsonb_build_object('line', x.line, 'message', 'Vous n''avez pas le droit de modifier cette fiche.');
      end;
    end loop;
    if p_confirm then
      perform private.log(p_tenant, p_actor, 'data.imported', p_kind, null, jsonb_build_object('created', v_created, 'updated', v_updated));
    else
      raise exception using errcode = 'CNG00';  -- undoes the lines; the counts stay
    end if;
  exception when sqlstate 'CNG00' then null;
  end;
  return jsonb_build_object('created', v_created, 'updated', v_updated, 'known', v_known, 'errors', v_errors);
end $$;

-- The same columns, to correct the records in a spreadsheet and bring them back.
create function core.list_file(p_tenant uuid, p_actor uuid, p_kind text, p_entity uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  perform private.require_file_right(p_tenant, p_actor, p_kind);
  select coalesce(jsonb_agg(private.file_record(p_kind, q.id) order by lower(q.name), q.id), '[]') into v from (
    select id, name from billing.customers where p_kind = 'customers' and tenant_id = p_tenant and not archived
    union all select id, name from billing.products where p_kind = 'products' and tenant_id = p_tenant and not archived
    union all select id, legal_name from procurement.suppliers where p_kind = 'suppliers' and tenant_id = p_tenant and is_active
    union all select id, name from inventory.products where p_kind = 'stock_items' and tenant_id = p_tenant and is_active
    union all select id, last_name from hr.employees where p_kind = 'employees' and tenant_id = p_tenant and status <> 'terminated' and (p_entity is null or entity_id = p_entity)
      and private.has_permission(p_tenant, p_actor, 'hr.employee.manage', entity_id)
    union all select id, company_name from crm.leads where p_kind = 'leads' and tenant_id = p_tenant and status <> 'converted') q;
  perform private.log(p_tenant, p_actor, 'data.exported', p_kind, null, jsonb_build_object('lines', jsonb_array_length(v)));
  return v;
end $$;

-- One's own name and telephone

create function iam.save_profile(p_actor uuid, p_full_name text, p_phone text) returns void
language sql security definer set search_path = '' as $$
  insert into iam.profiles (user_id, full_name, phone) values (p_actor, nullif(p_full_name, ''), nullif(p_phone, ''))
  on conflict (user_id) do update set full_name = excluded.full_name, phone = excluded.phone, updated_at = now()
$$;

select pg_temp.patch('iam.list_members'::regproc, '''email'', u.email,', '''email'', u.email, ''name'', (select full_name from iam.profiles where user_id = m.user_id),');

create function private.entities_with(p_tenant uuid, p_actor uuid, p_permission text) returns uuid[]
language sql stable set search_path = '' as $$
  select coalesce(array_agg(e.id), '{}') from core.entities e where e.tenant_id = p_tenant and exists (
    select 1 from private.member_permissions(p_tenant, p_actor) m where m.permission = p_permission and (m.entity_id is null or m.entity_id = e.id))
$$;

-- A word found in the data the caller can read. `tab` and `id` open it in the console.
create function core.search(p_tenant uuid, p_actor uuid, p_text text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare q text := lower(btrim(p_text)); v_digits text := regexp_replace(p_text, '\s', '', 'g');
  v_finance uuid[] := private.entities_with(p_tenant, p_actor, 'finance.read'); v_buys uuid[] := private.entities_with(p_tenant, p_actor, 'procurement.read');
  v_hr uuid[] := private.entities_with(p_tenant, p_actor, 'hr.employee.read') || private.entities_with(p_tenant, p_actor, 'hr.employee.manage');
  v_crm uuid[] := private.entities_with(p_tenant, p_actor, 'crm.read');
begin
  perform private.require_member(p_tenant, p_actor);
  if length(q) < 2 then return '[]'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('tab', f.tab, 'id', f.id, 'name', f.name, 'detail', f.detail) order by f.position, f.rank, f.name), '[]') from (
    (select 1 as position, strpos(lower(name), q) = 0 as rank, 'customers' as tab, id, name, concat_ws(' · ', nullif(city, ''), nullif(siren, '')) as detail from billing.customers
      where tenant_id = p_tenant and cardinality(v_finance) > 0 and not archived and (strpos(lower(name || ' ' || email || ' ' || city), q) > 0 or (siren <> '' and siren = v_digits)) order by 2, name limit 5)
    union all (select 2, false, case kind when 'quote' then 'quotes' else 'invoices' end, id, coalesce(number, 'Brouillon'), concat_ws(' · ', customer_name, replace(to_char(total_ttc, 'FM999999999990.00'), '.', ',') || ' €')
      from billing.document_overview where tenant_id = p_tenant and entity_id = any (v_finance) and strpos(lower(concat_ws(' ', number, customer_name, purchase_order)), q) > 0 order by created_at desc limit 8)
    union all (select 3, false, 'suppliers', id, legal_name, code from procurement.suppliers
      where tenant_id = p_tenant and cardinality(v_buys) > 0 and is_active and strpos(lower(legal_name || ' ' || code), q) > 0 order by legal_name limit 5)
    union all (select 4, false, 'orders', o.id, o.order_number, s.legal_name from procurement.purchase_orders o join procurement.suppliers s on s.id = o.supplier_id
      where o.tenant_id = p_tenant and o.entity_id = any (v_buys) and strpos(lower(o.order_number || ' ' || s.legal_name), q) > 0 order by o.created_at desc limit 5)
    union all (select 5, false, 'supplier_invoices', i.id, i.supplier_invoice_number, s.legal_name from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id
      where i.tenant_id = p_tenant and i.entity_id = any (v_buys) and strpos(lower(i.supplier_invoice_number || ' ' || s.legal_name), q) > 0 order by i.created_at desc limit 5)
    union all (select 6, false, 'leads', id, company_name, contact_name from crm.leads
      where tenant_id = p_tenant and cardinality(v_crm) > 0 and status <> 'converted' and strpos(lower(concat_ws(' ', company_name, contact_name, email)), q) > 0 order by company_name limit 5)
    union all (select 7, false, 'opportunities', o.id, o.name, c.name from crm.opportunities o join billing.customers c on c.id = o.customer_id
      where o.tenant_id = p_tenant and o.entity_id = any (v_crm) and strpos(lower(o.name || ' ' || c.name), q) > 0 order by o.created_at desc limit 5)
    union all (select 8, false, 'projects', p.id, p.name, p.code from projects.projects p
      where p.tenant_id = p_tenant and strpos(lower(p.name || ' ' || p.code), q) > 0 and private.can_see_project(p_actor, p) order by p.created_at desc limit 5)
    union all (select 9, false, 'employees', id, first_name || ' ' || last_name, job_title from hr.employees
      where tenant_id = p_tenant and entity_id = any (v_hr) and strpos(lower(first_name || ' ' || last_name || ' ' || employee_number), q) > 0 order by last_name limit 5)
    union all (select 10, false, 'documents', d.id, d.title, d.file_name from documents.records d
      where d.tenant_id = p_tenant and d.current_version > 0 and d.status <> 'archived' and strpos(lower(d.title || ' ' || d.file_name), q) > 0 and private.can_read_document(p_actor, d) order by d.updated_at desc limit 5)
  ) f);
end $$;

revoke all on function billing.save_customer(uuid, uuid, uuid, jsonb), billing.save_product(uuid, uuid, uuid, jsonb), private.require_file_right(uuid, uuid, text), private.file_record(text, uuid), private.entities_with(uuid, uuid, text),
  private.file_match(uuid, text, jsonb), core.import_file(uuid, uuid, text, uuid, jsonb, boolean, boolean), core.list_file(uuid, uuid, text, uuid), iam.save_profile(uuid, text, text),
  core.search(uuid, uuid, text) from public, anon, authenticated;
grant execute on function billing.save_customer(uuid, uuid, uuid, jsonb), billing.save_product(uuid, uuid, uuid, jsonb), core.import_file(uuid, uuid, text, uuid, jsonb, boolean, boolean),
  core.list_file(uuid, uuid, text, uuid), iam.save_profile(uuid, text, text), core.search(uuid, uuid, text) to service_role;
grant select on iam.profiles to service_role;

-- The rights of the reader are computed once for each request, not for each row: a list of 2,000 customers took seconds.
create function private.readable_tenants(p_permission text) returns setof uuid
language sql stable security definer set search_path = '' as $$
  select tenant_id from iam.tenant_memberships where user_id = (select auth.uid()) and private.has_permission_somewhere(tenant_id, user_id, p_permission)
$$;
create function private.readable_entities(p_permission text) returns setof uuid
language sql stable security definer set search_path = '' as $$
  select unnest(private.entities_with(tenant_id, user_id, p_permission)) from iam.tenant_memberships where user_id = (select auth.uid())
$$;
revoke all on function private.readable_tenants(text), private.readable_entities(text) from public, anon;
grant execute on function private.readable_tenants(text), private.readable_entities(text) to authenticated;
alter policy billing_read on billing.customers using (tenant_id in (select private.readable_tenants('finance.read')));
alter policy billing_read on billing.products using (tenant_id in (select private.readable_tenants('finance.read')));
alter policy billing_read on billing.company_profiles using (entity_id in (select private.readable_entities('finance.read')));
alter policy billing_read on billing.documents using (entity_id in (select private.readable_entities('finance.read')));
