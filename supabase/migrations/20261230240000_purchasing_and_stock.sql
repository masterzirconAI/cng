-- Suppliers, purchase orders, receipts, supplier invoices and stock.
-- As for the other modules, the browser loses its direct access: the backend calls the functions below.

revoke all on all tables in schema procurement, inventory from anon, authenticated;

insert into iam.permissions (code, module, description) values ('inventory.read', 'inventory', 'Read stock');
insert into iam.role_permissions (role_id, permission_id)
  select distinct rp.role_id, n.id from iam.role_permissions rp join iam.permissions p on p.id = rp.permission_id, iam.permissions n
  where n.code = 'inventory.read' and p.code in ('inventory.manage', 'procurement.read')
  on conflict do nothing;

alter table procurement.suppliers
  add column siren text not null default '', add column phone text not null default '', add column iban text not null default '',
  add column payment_terms_days integer not null default 30 check (payment_terms_days between 0 and 120);

-- Items and suppliers are shared by the entities of a company. Warehouses and orders belong to one entity.
alter table inventory.products
  add column min_quantity numeric(16,3) not null default 0 check (min_quantity >= 0), add column is_active boolean not null default true;
alter table inventory.warehouses
  add column entity_id uuid not null, add column is_active boolean not null default true,
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id);
create index on inventory.warehouses (tenant_id, entity_id);
-- Weighted average cost, recalculated at each entry.
alter table inventory.stock_balances add column average_cost numeric(14,4) not null default 0;

alter table procurement.purchase_orders
  add column entity_id uuid not null, add column notes text not null default '', add column total_ht numeric(14,2) not null default 0,
  add column decided_by uuid references auth.users(id) on delete set null, add column decided_at timestamptz,
  add column decision_comment text not null default '', add column ordered_at timestamptz,
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id);
create index on procurement.purchase_orders (tenant_id, entity_id, order_date desc);
alter table procurement.purchase_order_lines
  add column position integer not null, add column unit text not null default 'unité', add column product_id uuid,
  add column received_quantity numeric(12,3) not null default 0, add check (received_quantity between 0 and quantity),
  add unique (tenant_id, id), add foreign key (tenant_id, product_id) references inventory.products (tenant_id, id);
create index on procurement.purchase_order_lines (tenant_id, product_id);

create table procurement.receipts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  purchase_order_id uuid not null,
  warehouse_id uuid,
  received_on date not null,
  reference text not null default '',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (tenant_id, id),
  foreign key (tenant_id, purchase_order_id) references procurement.purchase_orders (tenant_id, id),
  foreign key (tenant_id, warehouse_id) references inventory.warehouses (tenant_id, id)
);
create index on procurement.receipts (tenant_id, purchase_order_id);
create index on procurement.receipts (tenant_id, warehouse_id);
create table procurement.receipt_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  receipt_id uuid not null,
  order_line_id uuid not null,
  quantity numeric(12,3) not null check (quantity > 0),
  unique (receipt_id, order_line_id),
  foreign key (tenant_id, receipt_id) references procurement.receipts (tenant_id, id) on delete cascade,
  foreign key (tenant_id, order_line_id) references procurement.purchase_order_lines (tenant_id, id)
);
create index on procurement.receipt_lines (tenant_id, order_line_id);
alter table procurement.receipts enable row level security;
alter table procurement.receipt_lines enable row level security;
revoke all on procurement.receipts, procurement.receipt_lines from anon, authenticated;

alter table procurement.supplier_invoices
  add column entity_id uuid not null, add column total_ht numeric(14,2) not null default 0,
  add column created_by uuid references auth.users(id) on delete set null, add column created_at timestamptz not null default now(),
  add column decided_by uuid references auth.users(id) on delete set null, add column decided_at timestamptz,
  add column decision_comment text not null default '', add column paid_on date,
  add check (status in ('received', 'approved', 'rejected', 'paid')), add check (total > 0 and total_ht between 0 and total),
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id);
create index on procurement.supplier_invoices (tenant_id, entity_id);
create index on procurement.supplier_invoices (tenant_id, purchase_order_id);

alter table inventory.stock_movements
  add column unit_cost numeric(14,4) not null default 0, add column reason text not null default '', add column receipt_id uuid,
  add column created_by uuid references auth.users(id) on delete set null,
  add foreign key (tenant_id, receipt_id) references procurement.receipts (tenant_id, id),
  add check (movement_type in ('receipt', 'entry', 'issue', 'transfer', 'adjustment')),
  add check (from_warehouse_id is not null or to_warehouse_id is not null), add check (from_warehouse_id is distinct from to_warehouse_id);
create index on inventory.stock_movements (tenant_id, product_id, occurred_at desc);
create index on inventory.stock_movements (tenant_id, receipt_id);

-- Rights ------------------------------------------------------------------------------------

create function private.require_right(p_tenant uuid, p_actor uuid, p_permission text, p_feature text, p_entity uuid default null) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, p_permission, p_entity) or not private.tenant_has_feature(p_tenant, p_feature) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

-- For what the entities share: the right in any of them is enough.
create function private.require_right_somewhere(p_tenant uuid, p_actor uuid, p_permission text, p_feature text) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, p_permission) or not private.tenant_has_feature(p_tenant, p_feature) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

-- Whoever recorded an order or an invoice does not approve it, except a company administrator.
create function private.can_approve_purchase(p_tenant uuid, p_actor uuid, p_entity uuid, p_author uuid) returns boolean
language sql stable set search_path = '' as $$
  select private.has_permission(p_tenant, p_actor, 'procurement.approve', p_entity)
    and (p_author is distinct from p_actor or private.has_permission(p_tenant, p_actor, 'tenant.manage'))
$$;

-- Stock -------------------------------------------------------------------------------------

create function inventory.overview(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'inventory.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object(
    'warehouses', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'entity_id', entity_id, 'code', code, 'name', name, 'is_active', is_active,
        'can_manage', private.has_permission(p_tenant, p_actor, 'inventory.manage', entity_id)) order by name), '[]')
      from inventory.warehouses where tenant_id = p_tenant and private.has_permission(p_tenant, p_actor, 'inventory.read', entity_id)),
    'products', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'sku', p.sku, 'name', p.name, 'unit', p.unit_of_measure,
        'min_quantity', p.min_quantity, 'is_active', p.is_active, 'stock', b.stock, 'quantity', b.quantity, 'value', b.value,
        'is_low', p.is_active and b.quantity < p.min_quantity) order by p.name), '[]')
      from inventory.products p cross join lateral (
        select coalesce(jsonb_agg(jsonb_build_object('warehouse_id', w.id, 'quantity', s.quantity_on_hand, 'average_cost', s.average_cost)
            order by w.name) filter (where s.quantity_on_hand > 0), '[]') as stock,
          coalesce(sum(s.quantity_on_hand), 0) as quantity, coalesce(sum(round(s.quantity_on_hand * s.average_cost, 2)), 0) as value
        from inventory.stock_balances s join inventory.warehouses w on w.id = s.warehouse_id
        where s.product_id = p.id and private.has_permission(p_tenant, p_actor, 'inventory.read', w.entity_id)) b
      where p.tenant_id = p_tenant));
end $$;

create function inventory.list_movements(p_tenant uuid, p_actor uuid, p_product uuid, p_offset int, p_limit int) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.occurred_at desc, x.id), '[]') from (
    select m.id, m.occurred_at, m.movement_type as type, m.quantity, m.unit_cost, m.reason, p.name as product, p.sku, p.unit_of_measure as unit,
      f.name as from_warehouse, t.name as to_warehouse, o.order_number, u.email as created_by
    from inventory.stock_movements m join inventory.products p on p.id = m.product_id
    left join inventory.warehouses f on f.id = m.from_warehouse_id left join inventory.warehouses t on t.id = m.to_warehouse_id
    left join procurement.receipts r on r.id = m.receipt_id left join procurement.purchase_orders o on o.id = r.purchase_order_id
    left join auth.users u on u.id = m.created_by
    where m.tenant_id = p_tenant and (p_product is null or m.product_id = p_product)
      and (private.has_permission(p_tenant, p_actor, 'inventory.read', f.entity_id) and f.id is not null
        or private.has_permission(p_tenant, p_actor, 'inventory.read', t.entity_id) and t.id is not null)
    order by m.occurred_at desc, m.id offset p_offset limit p_limit) x
$$;

create function inventory.save_product(p_tenant uuid, p_actor uuid, p_id uuid, p_sku text, p_name text, p_unit text, p_min_quantity numeric, p_is_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'inventory.manage', 'inventory');
  if exists (select 1 from inventory.products where tenant_id = p_tenant and sku = p_sku and id is distinct from p_id) then
    raise exception 'Cette référence est déjà utilisée.';
  end if;
  if not p_is_active and exists (select 1 from inventory.stock_balances where tenant_id = p_tenant and product_id = p_id and quantity_on_hand > 0) then
    raise exception 'Cet article est encore en stock.';
  end if;
  if p_id is null then
    insert into inventory.products (tenant_id, sku, name, unit_of_measure, min_quantity, is_active)
    values (p_tenant, p_sku, p_name, p_unit, p_min_quantity, p_is_active) returning id into v_id;
  else
    update inventory.products set sku = p_sku, name = p_name, unit_of_measure = p_unit, min_quantity = p_min_quantity, is_active = p_is_active
    where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Article introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'stock_item.saved', 'stock_item', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;

create function inventory.save_warehouse(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_code text, p_name text, p_is_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare w inventory.warehouses; v_id uuid := p_id;
begin
  perform private.require_right(p_tenant, p_actor, 'inventory.manage', 'inventory', p_entity);
  if exists (select 1 from inventory.warehouses where tenant_id = p_tenant and code = p_code and id is distinct from p_id) then
    raise exception 'Ce code est déjà utilisé.';
  end if;
  if p_id is null then
    if not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity) then
      raise exception 'Société introuvable.' using errcode = 'P0002';
    end if;
    insert into inventory.warehouses (tenant_id, entity_id, code, name, is_active) values (p_tenant, p_entity, p_code, p_name, p_is_active) returning id into v_id;
  else
    select * into w from inventory.warehouses where tenant_id = p_tenant and id = p_id for update;
    if w.id is null then raise exception 'Entrepôt introuvable.' using errcode = 'P0002'; end if;
    if w.entity_id <> p_entity then raise exception 'Un entrepôt ne change pas de société.'; end if;
    if not p_is_active and exists (select 1 from inventory.stock_balances where warehouse_id = p_id and quantity_on_hand > 0) then
      raise exception 'Cet entrepôt contient encore du stock.';
    end if;
    update inventory.warehouses set code = p_code, name = p_name, is_active = p_is_active where id = p_id;
  end if;
  perform private.log(p_tenant, p_actor, 'warehouse.saved', 'warehouse', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;

-- The only way stock changes. The caller has checked the rights.
create function private.move_stock(p_tenant uuid, p_actor uuid, p_product uuid, p_from uuid, p_to uuid, p_type text, p_quantity numeric,
  p_unit_cost numeric, p_reason text, p_receipt uuid) returns uuid
language plpgsql set search_path = '' as $$
declare b inventory.stock_balances; v_cost numeric := coalesce(p_unit_cost, 0); v_id uuid;
begin
  -- One movement of an item at a time: two transfers in opposite directions cannot block each other.
  perform 1 from inventory.products where tenant_id = p_tenant and id = p_product for update;
  if p_from is not null then
    select * into b from inventory.stock_balances where tenant_id = p_tenant and product_id = p_product and warehouse_id = p_from for update;
    if b.id is null or b.quantity_on_hand - b.quantity_reserved < p_quantity then
      raise exception 'Stock insuffisant : % disponible.', trim_scale(coalesce(b.quantity_on_hand - b.quantity_reserved, 0));
    end if;
    v_cost := b.average_cost;
    update inventory.stock_balances set quantity_on_hand = quantity_on_hand - p_quantity where id = b.id;
  end if;
  if p_to is not null then
    insert into inventory.stock_balances (tenant_id, product_id, warehouse_id, quantity_on_hand, average_cost)
    values (p_tenant, p_product, p_to, p_quantity, v_cost)
    on conflict (tenant_id, product_id, warehouse_id) do update set quantity_on_hand = stock_balances.quantity_on_hand + excluded.quantity_on_hand,
      average_cost = (stock_balances.quantity_on_hand * stock_balances.average_cost + excluded.quantity_on_hand * excluded.average_cost)
        / (stock_balances.quantity_on_hand + excluded.quantity_on_hand);
  end if;
  insert into inventory.stock_movements (tenant_id, product_id, from_warehouse_id, to_warehouse_id, movement_type, quantity, unit_cost, reason, receipt_id, created_by)
  values (p_tenant, p_product, p_from, p_to, p_type, p_quantity, v_cost, p_reason, p_receipt, p_actor) returning id into v_id;
  return v_id;
end $$;

create function private.open_warehouse(p_tenant uuid, p_actor uuid, p_id uuid, p_permission text) returns inventory.warehouses
language plpgsql stable set search_path = '' as $$
declare w inventory.warehouses;
begin
  select * into w from inventory.warehouses where tenant_id = p_tenant and id = p_id;
  if w.id is null or not w.is_active then raise exception 'Entrepôt introuvable ou inactif.' using errcode = 'P0002'; end if;
  if p_permission is not null then perform private.require_right(p_tenant, p_actor, p_permission, 'inventory', w.entity_id); end if;
  return w;
end $$;

-- entry, issue, transfer (to p_to), or count: p_quantity is then what was found, and the difference is adjusted.
create function inventory.record_movement(p_tenant uuid, p_actor uuid, p_type text, p_product uuid, p_warehouse uuid, p_to uuid,
  p_quantity numeric, p_unit_cost numeric, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare w inventory.warehouses; v_product inventory.products; v_current numeric; v_cost numeric; v_id uuid;
begin
  w := private.open_warehouse(p_tenant, p_actor, p_warehouse, 'inventory.manage');
  select * into v_product from inventory.products where tenant_id = p_tenant and id = p_product for update;
  if v_product.id is null or not v_product.is_active then raise exception 'Article introuvable ou inactif.' using errcode = 'P0002'; end if;
  if p_type <> 'count' and p_quantity <= 0 then raise exception 'La quantité doit être positive.'; end if;
  if p_type = 'entry' then
    v_id := private.move_stock(p_tenant, p_actor, p_product, null, w.id, 'entry', p_quantity, p_unit_cost, p_reason, null);
  elsif p_type = 'issue' then
    v_id := private.move_stock(p_tenant, p_actor, p_product, w.id, null, 'issue', p_quantity, null, p_reason, null);
  elsif p_type = 'transfer' then
    if p_to = w.id then raise exception 'Choisissez deux entrepôts différents.'; end if;
    if (private.open_warehouse(p_tenant, p_actor, p_to, 'inventory.manage')).entity_id <> w.entity_id then
      raise exception 'Un transfert entre deux sociétés est une vente : passez par une facture.';
    end if;
    v_id := private.move_stock(p_tenant, p_actor, p_product, w.id, p_to, 'transfer', p_quantity, null, p_reason, null);
  elsif p_type = 'count' then
    select quantity_on_hand, average_cost into v_current, v_cost from inventory.stock_balances where tenant_id = p_tenant and product_id = p_product and warehouse_id = w.id;
    v_current := coalesce(v_current, 0);
    if p_quantity = v_current then raise exception 'Le stock est déjà de %.', trim_scale(v_current); end if;
    v_id := private.move_stock(p_tenant, p_actor, p_product, case when p_quantity < v_current then w.id end, case when p_quantity > v_current then w.id end,
      'adjustment', abs(p_quantity - v_current), coalesce(v_cost, p_unit_cost), p_reason, null);
  else
    raise exception 'Type de mouvement inconnu.';
  end if;
  perform private.log(p_tenant, p_actor, 'stock.moved', 'stock_movement', v_id, jsonb_build_object('name', v_product.name, 'type', p_type, 'quantity', p_quantity));
  return v_id;
end $$;

-- Suppliers ---------------------------------------------------------------------------------

create function procurement.list_suppliers(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'procurement.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', legal_name, 'email', coalesce(email, ''), 'phone', phone, 'siren', siren,
      'vat_number', coalesce(vat_number, ''), 'iban', iban, 'payment_terms_days', payment_terms_days, 'country_code', country_code,
      'address', coalesce(address ->> 'line', ''), 'postal_code', coalesce(address ->> 'postal_code', ''), 'city', coalesce(address ->> 'city', ''),
      'is_active', is_active) order by legal_name), '[]') from procurement.suppliers where tenant_id = p_tenant);
end $$;

create function procurement.save_supplier(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r procurement.suppliers := jsonb_populate_record(null::procurement.suppliers, p_data - 'address'); v_id uuid := p_id; v_old text;
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'procurement.manage', 'procurement');
  if exists (select 1 from procurement.suppliers where tenant_id = p_tenant and code = r.code and id is distinct from p_id) then
    raise exception 'Ce code est déjà utilisé.';
  end if;
  if p_id is null then
    insert into procurement.suppliers (tenant_id, code, legal_name) values (p_tenant, r.code, p_data ->> 'name') returning id into v_id;
  else
    select iban into v_old from procurement.suppliers where tenant_id = p_tenant and id = p_id for update;
    if not found then raise exception 'Fournisseur introuvable.' using errcode = 'P0002'; end if;
  end if;
  update procurement.suppliers set code = r.code, legal_name = p_data ->> 'name', email = r.email, phone = r.phone, siren = r.siren, vat_number = r.vat_number,
    iban = r.iban, payment_terms_days = r.payment_terms_days, country_code = r.country_code, is_active = r.is_active,
    address = jsonb_build_object('line', p_data ->> 'address', 'postal_code', p_data ->> 'postal_code', 'city', p_data ->> 'city')
  where id = v_id;
  -- A changed bank account is a common fraud: it has its own line in the log.
  perform private.log(p_tenant, p_actor, case when v_old is distinct from r.iban and p_id is not null then 'supplier.iban_changed' else 'supplier.saved' end,
    'supplier', v_id, jsonb_build_object('name', p_data ->> 'name'));
  return v_id;
end $$;

-- Purchase orders ---------------------------------------------------------------------------

create function procurement.list_orders(p_tenant uuid, p_actor uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]') from (
    select o.id, o.entity_id, o.order_number as number, o.supplier_id, s.legal_name as supplier, o.order_date, o.expected_date, o.total_ht, o.total, o.status, o.created_at,
      o.status = 'submitted' and private.can_approve_purchase(p_tenant, p_actor, o.entity_id, o.created_by) as can_decide
    from procurement.purchase_orders o join procurement.suppliers s on s.id = o.supplier_id
    where o.tenant_id = p_tenant and private.has_permission(p_tenant, p_actor, 'procurement.read', o.entity_id)
    order by o.created_at desc limit 500) x
$$;

create function procurement.get_order(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o procurement.purchase_orders; v_manage boolean;
begin
  select * into o from procurement.purchase_orders where tenant_id = p_tenant and id = p_id;
  if o.id is null or not private.has_permission(p_tenant, p_actor, 'procurement.read', o.entity_id) then
    raise exception 'Commande introuvable.' using errcode = 'P0002';
  end if;
  v_manage := private.has_permission(p_tenant, p_actor, 'procurement.manage', o.entity_id);
  return jsonb_build_object('id', o.id, 'entity_id', o.entity_id, 'number', o.order_number, 'supplier_id', o.supplier_id,
    'supplier', (select legal_name from procurement.suppliers where id = o.supplier_id), 'order_date', o.order_date, 'expected_date', o.expected_date,
    'notes', o.notes, 'total_ht', o.total_ht, 'total', o.total, 'status', o.status, 'decision_comment', o.decision_comment,
    'created_by', (select email from auth.users where id = o.created_by), 'decided_by', (select email from auth.users where id = o.decided_by),
    'can_manage', v_manage, 'can_decide', o.status = 'submitted' and private.can_approve_purchase(p_tenant, p_actor, o.entity_id, o.created_by),
    'can_receive', o.status in ('ordered', 'partially_received') and (v_manage or private.has_permission(p_tenant, p_actor, 'inventory.manage', o.entity_id)),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'product_id', l.product_id, 'description', l.description, 'quantity', l.quantity, 'unit', l.unit,
        'unit_price', l.unit_price, 'vat_rate', l.tax_rate, 'received_quantity', l.received_quantity) order by l.position), '[]')
      from procurement.purchase_order_lines l where l.purchase_order_id = o.id),
    'receipts', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'received_on', r.received_on, 'reference', r.reference, 'warehouse', w.name, 'created_by', u.email,
        'lines', (select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', x.quantity, 'unit', l.unit) order by l.position)
          from procurement.receipt_lines x join procurement.purchase_order_lines l on l.id = x.order_line_id where x.receipt_id = r.id)) order by r.created_at desc), '[]')
      from procurement.receipts r left join inventory.warehouses w on w.id = r.warehouse_id left join auth.users u on u.id = r.created_by where r.purchase_order_id = o.id),
    'invoices', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'number', i.supplier_invoice_number, 'total', i.total, 'status', i.status) order by i.invoice_date), '[]')
      from procurement.supplier_invoices i where i.purchase_order_id = o.id));
end $$;

create function procurement.save_order(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_supplier uuid, p_order_date date, p_expected_date date,
  p_notes text, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o procurement.purchase_orders; v_id uuid := p_id; v_year text := to_char(billing.today(), 'YYYY');
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', p_entity);
  if not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity and is_active) then
    raise exception 'Société introuvable ou inactive.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from procurement.suppliers where tenant_id = p_tenant and id = p_supplier and is_active) then
    raise exception 'Fournisseur introuvable ou inactif.' using errcode = 'P0002';
  end if;
  if p_expected_date < p_order_date then raise exception 'La livraison est prévue avant la commande.'; end if;
  if jsonb_array_length(p_lines) = 0 then raise exception 'Ajoutez au moins une ligne.'; end if;
  if exists (select 1 from jsonb_array_elements(p_lines) x where x ->> 'product_id' is not null and not exists (
      select 1 from inventory.products where tenant_id = p_tenant and id = (x ->> 'product_id')::uuid and is_active)) then
    raise exception 'Article introuvable ou inactif.' using errcode = 'P0002';
  end if;
  if p_id is null then
    perform 1 from platform.tenants where id = p_tenant for update;  -- one new number at a time
    insert into procurement.purchase_orders (tenant_id, entity_id, supplier_id, order_number, created_by)
    select p_tenant, p_entity, p_supplier, 'BC-' || v_year || '-' || lpad((coalesce(max(split_part(order_number, '-', 3)::int), 0) + 1)::text, 4, '0'), p_actor
    from procurement.purchase_orders where tenant_id = p_tenant and order_number like 'BC-' || v_year || '-%' returning id into v_id;
  else
    select * into o from procurement.purchase_orders where tenant_id = p_tenant and id = p_id for update;
    if o.id is null then raise exception 'Commande introuvable.' using errcode = 'P0002'; end if;
    perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', o.entity_id);
    if o.status not in ('draft', 'rejected') then raise exception 'Cette commande ne peut plus être modifiée.'; end if;
    delete from procurement.purchase_order_lines where purchase_order_id = p_id;
  end if;
  insert into procurement.purchase_order_lines (tenant_id, purchase_order_id, position, product_id, description, quantity, unit, unit_price, tax_rate)
  select p_tenant, v_id, n, (x ->> 'product_id')::uuid, x ->> 'description', (x ->> 'quantity')::numeric, x ->> 'unit', (x ->> 'unit_price')::numeric, (x ->> 'vat_rate')::numeric
  from jsonb_array_elements(p_lines) with ordinality t(x, n);
  -- Whoever last changed the content is its author: they cannot approve it.
  update procurement.purchase_orders set entity_id = p_entity, supplier_id = p_supplier, order_date = p_order_date, expected_date = p_expected_date, notes = p_notes,
    status = 'draft', created_by = p_actor, decided_by = null, decided_at = null, decision_comment = '', total_ht = t.ht, total = t.ht + t.vat
  from (select sum(ht) as ht, sum(round(ht * tax_rate / 100, 2)) as vat from (
    select tax_rate, sum(round(quantity * unit_price, 2)) as ht from procurement.purchase_order_lines where purchase_order_id = v_id group by tax_rate) r) t
  where id = v_id;
  return v_id;
end $$;

create function private.lock_order(p_tenant uuid, p_actor uuid, p_id uuid) returns procurement.purchase_orders
language plpgsql set search_path = '' as $$
declare o procurement.purchase_orders;
begin
  select * into o from procurement.purchase_orders where tenant_id = p_tenant and id = p_id for update;
  if o.id is null or not private.has_permission(p_tenant, p_actor, 'procurement.read', o.entity_id)
      and not private.has_permission(p_tenant, p_actor, 'inventory.manage', o.entity_id) then
    raise exception 'Commande introuvable.' using errcode = 'P0002';
  end if;
  return o;
end $$;

-- submit, order (sent to the supplier), cancel, or close (the rest will not be delivered).
create function procurement.advance_order(p_tenant uuid, p_actor uuid, p_id uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare o procurement.purchase_orders := private.lock_order(p_tenant, p_actor, p_id); v_status text;
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', o.entity_id);
  v_status := case
    when p_action = 'submit' and o.status = 'draft' then 'submitted'
    when p_action = 'order' and o.status = 'approved' then 'ordered'
    when p_action = 'cancel' and o.status in ('draft', 'submitted', 'approved', 'rejected', 'ordered') then 'cancelled'
    when p_action = 'close' and o.status = 'partially_received' then 'received' end;
  if v_status is null then raise exception 'Cette action n''est pas possible dans l''état actuel de la commande.'; end if;
  update procurement.purchase_orders set status = v_status, ordered_at = case when p_action = 'order' then now() else ordered_at end where id = p_id;
  perform private.log(p_tenant, p_actor, 'purchase_order.' || case p_action when 'submit' then 'submitted' when 'order' then 'ordered' when 'cancel' then 'cancelled' else 'closed' end,
    'purchase_order', p_id, jsonb_build_object('number', o.order_number, 'amount', o.total));
end $$;

create function procurement.decide_order(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean, p_comment text) returns void
language plpgsql security definer set search_path = '' as $$
declare o procurement.purchase_orders := private.lock_order(p_tenant, p_actor, p_id);
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.approve', 'procurement', o.entity_id);
  if not private.can_approve_purchase(p_tenant, p_actor, o.entity_id, o.created_by) then
    raise exception 'Une autre personne doit valider votre commande.';
  end if;
  if o.status <> 'submitted' then raise exception 'Cette commande n''est plus en attente.'; end if;
  perform private.check_comment(p_approved, p_comment);
  update procurement.purchase_orders set status = case when p_approved then 'approved' else 'rejected' end, decided_by = p_actor, decided_at = now(),
    decision_comment = p_comment where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_approved then 'purchase_order.approved' else 'purchase_order.rejected' end, 'purchase_order', p_id,
    jsonb_build_object('number', o.order_number, 'amount', o.total));
end $$;

create function procurement.receive_order(p_tenant uuid, p_actor uuid, p_id uuid, p_received_on date, p_reference text, p_warehouse uuid, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o procurement.purchase_orders := private.lock_order(p_tenant, p_actor, p_id); w inventory.warehouses; l record; v_id uuid;
begin
  if not private.tenant_has_feature(p_tenant, 'procurement') or not (private.has_permission(p_tenant, p_actor, 'procurement.manage', o.entity_id)
      or private.has_permission(p_tenant, p_actor, 'inventory.manage', o.entity_id)) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if o.status not in ('ordered', 'partially_received') then raise exception 'Cette commande n''attend pas de livraison.'; end if;
  if p_received_on > billing.today() then raise exception 'La date de réception est dans le futur.'; end if;
  if jsonb_array_length(p_lines) = 0 then raise exception 'Indiquez ce qui a été reçu.'; end if;
  if p_warehouse is not null then
    w := private.open_warehouse(p_tenant, p_actor, p_warehouse, null);
    if w.entity_id <> o.entity_id then raise exception 'Cet entrepôt appartient à une autre société.'; end if;
  end if;
  insert into procurement.receipts (tenant_id, purchase_order_id, warehouse_id, received_on, reference, created_by)
  values (p_tenant, p_id, p_warehouse, p_received_on, p_reference, p_actor) returning id into v_id;
  for l in select x.quantity as received, y.* from jsonb_to_recordset(p_lines) x(line_id uuid, quantity numeric)
      left join procurement.purchase_order_lines y on y.id = x.line_id and y.purchase_order_id = p_id order by y.product_id loop
    if l.id is null then raise exception 'Ligne introuvable.' using errcode = 'P0002'; end if;
    if l.received > l.quantity - l.received_quantity then
      raise exception '% : il reste % à recevoir.', l.description, trim_scale(l.quantity - l.received_quantity);
    end if;
    insert into procurement.receipt_lines (tenant_id, receipt_id, order_line_id, quantity) values (p_tenant, v_id, l.id, l.received);
    update procurement.purchase_order_lines set received_quantity = received_quantity + l.received where id = l.id;
    if l.product_id is not null then
      if p_warehouse is null then raise exception 'Choisissez l''entrepôt qui reçoit les articles.'; end if;
      perform private.move_stock(p_tenant, p_actor, l.product_id, null, p_warehouse, 'receipt', l.received, l.unit_price, '', v_id);
    end if;
  end loop;
  update procurement.purchase_orders set status = case when exists (select 1 from procurement.purchase_order_lines
    where purchase_order_id = p_id and received_quantity < quantity) then 'partially_received' else 'received' end where id = p_id;
  perform private.log(p_tenant, p_actor, 'purchase_order.received', 'purchase_order', p_id, jsonb_build_object('number', o.order_number));
  return v_id;
end $$;

-- Supplier invoices ---------------------------------------------------------------------------

create function procurement.list_invoices(p_tenant uuid, p_actor uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.invoice_date desc, x.created_at desc), '[]') from (
    select i.id, i.entity_id, i.supplier_id, s.legal_name as supplier, i.supplier_invoice_number as number, i.invoice_date, i.due_date, i.total_ht, i.total, i.status,
      i.decision_comment, i.paid_on, i.created_at, i.purchase_order_id, o.order_number,
      i.status in ('received', 'approved') and i.due_date < billing.today() as is_overdue,
      -- Billed on this order, by every invoice that was not refused, compared with what was received.
      case when o.id is not null then (select coalesce(sum(total_ht), 0) from procurement.supplier_invoices where purchase_order_id = o.id and status <> 'rejected') end as order_invoiced_ht,
      case when o.id is not null then (select coalesce(sum(round(received_quantity * unit_price, 2)), 0) from procurement.purchase_order_lines where purchase_order_id = o.id) end as order_received_ht,
      (select file_name from documents.records where id = i.document_id and current_version > 0) as file_name,
      i.status in ('received', 'rejected') and private.has_permission(p_tenant, p_actor, 'procurement.manage', i.entity_id) as can_manage,
      i.status = 'received' and private.can_approve_purchase(p_tenant, p_actor, i.entity_id, i.created_by) as can_decide,
      i.status = 'approved' and private.has_permission(p_tenant, p_actor, 'finance.manage', i.entity_id) as can_pay
    from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id left join procurement.purchase_orders o on o.id = i.purchase_order_id
    where i.tenant_id = p_tenant and private.has_permission(p_tenant, p_actor, 'procurement.read', i.entity_id)
    order by i.invoice_date desc, i.created_at desc limit 500) x
$$;

create function private.lock_supplier_invoice(p_tenant uuid, p_actor uuid, p_id uuid, p_permission text) returns procurement.supplier_invoices
language plpgsql set search_path = '' as $$
declare i procurement.supplier_invoices;
begin
  select * into i from procurement.supplier_invoices where tenant_id = p_tenant and id = p_id for update;
  if i.id is null or not private.has_permission(p_tenant, p_actor, 'procurement.read', i.entity_id) then
    raise exception 'Facture introuvable.' using errcode = 'P0002';
  end if;
  perform private.require_right(p_tenant, p_actor, p_permission, 'procurement', i.entity_id);
  return i;
end $$;

create function procurement.save_invoice(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_supplier uuid, p_order uuid, p_number text,
  p_invoice_date date, p_due_date date, p_total_ht numeric, p_total numeric) returns uuid
language plpgsql security definer set search_path = '' as $$
declare i procurement.supplier_invoices; o procurement.purchase_orders; v_id uuid := p_id; v_terms integer;
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', p_entity);
  if not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity) then raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  select payment_terms_days into v_terms from procurement.suppliers where tenant_id = p_tenant and id = p_supplier;
  if v_terms is null then raise exception 'Fournisseur introuvable.' using errcode = 'P0002'; end if;
  if p_invoice_date > billing.today() then raise exception 'La date de la facture est dans le futur.'; end if;
  if p_due_date < p_invoice_date then raise exception 'L''échéance précède la date de la facture.'; end if;
  if p_total_ht > p_total then raise exception 'Le montant HT dépasse le montant TTC.'; end if;
  if p_order is not null then
    select * into o from procurement.purchase_orders where tenant_id = p_tenant and id = p_order;
    if o.id is null or o.supplier_id <> p_supplier or o.entity_id <> p_entity then
      raise exception 'Cette commande n''est pas celle de ce fournisseur et de cette société.';
    end if;
    if o.status not in ('ordered', 'partially_received', 'received') then raise exception 'Cette commande n''a pas été passée.'; end if;
  end if;
  if exists (select 1 from procurement.supplier_invoices where tenant_id = p_tenant and supplier_id = p_supplier and supplier_invoice_number = p_number
      and id is distinct from p_id) then
    raise exception 'Cette facture de ce fournisseur est déjà enregistrée.';
  end if;
  if p_id is null then
    insert into procurement.supplier_invoices (tenant_id, entity_id, supplier_id, supplier_invoice_number, invoice_date, total, total_ht)
    values (p_tenant, p_entity, p_supplier, p_number, p_invoice_date, p_total, p_total_ht) returning id into v_id;
  else
    i := private.lock_supplier_invoice(p_tenant, p_actor, p_id, 'procurement.manage');
    if i.status not in ('received', 'rejected') then raise exception 'Cette facture est déjà validée.'; end if;
    if i.document_id is not null and i.entity_id <> p_entity then raise exception 'La facture a déjà un fichier : sa société ne peut plus changer.'; end if;
  end if;
  update procurement.supplier_invoices set entity_id = p_entity, supplier_id = p_supplier, purchase_order_id = p_order, supplier_invoice_number = p_number,
    invoice_date = p_invoice_date, due_date = coalesce(p_due_date, p_invoice_date + v_terms), total_ht = p_total_ht, total = p_total, status = 'received',
    created_by = p_actor, decided_by = null, decided_at = null, decision_comment = '' where id = v_id;
  perform private.log(p_tenant, p_actor, 'supplier_invoice.saved', 'supplier_invoice', v_id, jsonb_build_object('number', p_number, 'amount', p_total));
  return v_id;
end $$;

create function procurement.decide_invoice(p_tenant uuid, p_actor uuid, p_id uuid, p_approved boolean, p_comment text) returns void
language plpgsql security definer set search_path = '' as $$
declare i procurement.supplier_invoices := private.lock_supplier_invoice(p_tenant, p_actor, p_id, 'procurement.approve');
begin
  if not private.can_approve_purchase(p_tenant, p_actor, i.entity_id, i.created_by) then
    raise exception 'Une autre personne doit valider cette facture.';
  end if;
  if i.status <> 'received' then raise exception 'Cette facture n''est plus en attente.'; end if;
  perform private.check_comment(p_approved, p_comment);
  update procurement.supplier_invoices set status = case when p_approved then 'approved' else 'rejected' end, decided_by = p_actor, decided_at = now(),
    decision_comment = p_comment where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_approved then 'supplier_invoice.approved' else 'supplier_invoice.rejected' end, 'supplier_invoice', p_id,
    jsonb_build_object('number', i.supplier_invoice_number, 'amount', i.total));
end $$;

-- Records a payment made outside CNG.
create function procurement.pay_invoice(p_tenant uuid, p_actor uuid, p_id uuid, p_paid_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare i procurement.supplier_invoices := private.lock_supplier_invoice(p_tenant, p_actor, p_id, 'finance.manage');
begin
  if i.status <> 'approved' then raise exception 'Seule une facture validée peut être payée.'; end if;
  if p_paid_on > billing.today() then raise exception 'La date du paiement est dans le futur.'; end if;
  if p_paid_on < i.invoice_date then raise exception 'Le paiement précède la facture.'; end if;
  update procurement.supplier_invoices set status = 'paid', paid_on = p_paid_on where id = p_id;
  perform private.log(p_tenant, p_actor, 'supplier_invoice.paid', 'supplier_invoice', p_id, jsonb_build_object('number', i.supplier_invoice_number, 'amount', i.total));
end $$;

create function procurement.begin_invoice_file(p_tenant uuid, p_actor uuid, p_id uuid, p_file_name text, p_mime_type text, p_extension text,
  p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare i procurement.supplier_invoices := private.lock_supplier_invoice(p_tenant, p_actor, p_id, 'procurement.manage'); d documents.records;
begin
  if i.status not in ('received', 'rejected') then raise exception 'Cette facture est déjà validée.'; end if;
  if i.document_id is null then
    d := private.new_document(p_tenant, p_actor, i.entity_id, 'PROCUREMENT', 'Facture fournisseur ' || i.supplier_invoice_number, 'internal', p_file_name);
    update procurement.supplier_invoices set document_id = d.id where id = p_id;
  else
    select * into d from documents.records where id = i.document_id for update;
  end if;
  return private.reserve_version(d, p_actor, p_file_name, p_mime_type, p_extension, p_file_size, p_checksum, p_provider);
end $$;

create function procurement.open_invoice_file(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare i procurement.supplier_invoices; d documents.records;
begin
  select * into i from procurement.supplier_invoices where tenant_id = p_tenant and id = p_id;
  if i.id is null or not private.has_permission(p_tenant, p_actor, 'procurement.read', i.entity_id) then
    raise exception 'Facture introuvable.' using errcode = 'P0002';
  end if;
  select * into d from documents.records where id = i.document_id;
  return private.open_document(p_actor, d, null);
end $$;

revoke all on all functions in schema procurement, inventory from public, anon, authenticated;
grant usage on schema procurement, inventory to service_role;
grant execute on all functions in schema procurement, inventory to service_role;
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace and proname in (
    'require_right', 'require_right_somewhere', 'can_approve_purchase', 'move_stock', 'open_warehouse', 'lock_order', 'lock_supplier_invoice') loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
