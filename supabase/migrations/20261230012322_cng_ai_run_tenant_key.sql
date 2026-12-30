alter table ai.runs add constraint ai_runs_tenant_id_unique unique(tenant_id,id);
