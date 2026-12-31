-- Electronic invoices (Factur-X): the reason of a line without VAT becomes a code, and each party has an electronic address.
alter table billing.documents add column vat_category text not null default 'E' check (vat_category in ('E', 'AE', 'K', 'G'));
comment on column billing.documents.vat_category is 'Lines at 0 %: E exempt, AE reverse charge, K delivery inside the European Union, G export';
-- Address on the network of approved platforms. Empty: the SIREN.
alter table billing.company_profiles add column einvoice_address text not null default '' check (einvoice_address ~ '^[A-Za-z0-9_.-]{0,125}$');
alter table billing.customers add column einvoice_address text not null default '' check (einvoice_address ~ '^[A-Za-z0-9_.-]{0,125}$');

do $$ declare v text := pg_get_viewdef('billing.document_overview'::regclass); v_new text; begin
  v_new := regexp_replace(v, '(\s+FROM \(*billing\.documents d\M)', E',\n    d.vat_category\\1');  -- a view only accepts a new column at the end
  if v_new = v then raise exception 'billing.document_overview has changed'; end if;
  execute 'create or replace view billing.document_overview with (security_invoker = true) as ' || v_new;
end $$;

create function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed', p_function; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;
select pg_temp.patch('billing.save_document'::regproc, 'vat_note = coalesce(p_data ->> ''vat_note'', '''')',
  'vat_category = coalesce(p_data ->> ''vat_category'', ''E''), vat_note = coalesce(p_data ->> ''vat_note'', '''')');
select pg_temp.patch('billing.invoice_quote'::regproc, 'purchase_order, vat_note,', 'purchase_order, vat_category, vat_note,', 'd.purchase_order, d.vat_note', 'd.purchase_order, d.vat_category, d.vat_note');
select pg_temp.patch('billing.credit_invoice'::regproc, 'purchase_order, vat_note,', 'purchase_order, vat_category, vat_note,', 'd.purchase_order, d.vat_note', 'd.purchase_order, d.vat_category, d.vat_note');
select pg_temp.patch('billing.issue_document'::regproc, 'v_customer := to_jsonb(c);', 'v_customer := to_jsonb(c);
    if not profile.vat_exempt and d.vat_category in (''AE'', ''K'') and exists (select 1 from billing.document_lines where document_id = p_id and vat_rate = 0)
      and c.vat_number !~ ''^[A-Za-z]{2}'' then
      raise exception ''Le numéro de TVA du client est obligatoire, avec le code de son pays.'';
    end if;
    if not profile.vat_exempt and exists (select 1 from billing.document_lines where document_id = p_id and vat_rate = 0)
      and ((d.vat_category = ''K'' and c.country_code = ''FR'') or (d.vat_category = ''G'' and c.country_code = ''FR'')) then
      raise exception ''Le client est en France : choisissez un autre motif pour les lignes sans TVA.'';
    end if;');
