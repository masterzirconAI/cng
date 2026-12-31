-- Balances by account and third party, for the balance sheet and the income statement, with those of the year before.
create function finance.statement_balances(p_tenant uuid, p_actor uuid, p_year uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year); v_previous uuid;
begin
  select id into v_previous from finance.fiscal_years where entity_id = y.entity_id and ends_on = y.starts_on - 1;
  return (with balances as (
      select e.fiscal_year_id, a.code, l.aux_code, sum(l.debit - l.credit) as balance from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id
        join finance.accounts a on a.id = l.account_id where e.fiscal_year_id in (p_year, v_previous) and e.status = 'posted' group by 1, 2, 3 having sum(l.debit - l.credit) <> 0)
    select jsonb_build_object('code', y.code, 'starts_on', y.starts_on, 'ends_on', y.ends_on, 'closed', y.status = 'closed',
      'company', coalesce((select legal_name from billing.company_profiles where entity_id = y.entity_id), (select name from core.entities where id = y.entity_id)),
      'siren', coalesce((select siren from billing.company_profiles where entity_id = y.entity_id), ''),
      'drafts', (select count(*) from finance.journal_entries where fiscal_year_id = p_year and status = 'draft'),
      'balances', (select coalesce(jsonb_agg(jsonb_build_array(code, balance) order by code), '[]') from balances where fiscal_year_id = p_year),
      'previous', case when v_previous is not null then (select coalesce(jsonb_agg(jsonb_build_array(code, balance) order by code), '[]') from balances where fiscal_year_id = v_previous) end));
end $$;
revoke all on function finance.statement_balances from public, anon, authenticated;
grant execute on function finance.statement_balances to service_role;
