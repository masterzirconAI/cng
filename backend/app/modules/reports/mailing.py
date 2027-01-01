"""Saved reports sent by e-mail on their dates, as Excel files."""
import logging
import re

from postgrest.exceptions import APIError

from ... import mail
from ...config import get_settings
from ...spreadsheets import workbook
from .router import FILE

log = logging.getLogger("cng.worker")
HOW_OFTEN = {"daily": "chaque jour", "weekly": "chaque lundi", "monthly": "le premier de chaque mois"}


def send_next_report(sb, settings: dict) -> bool:
    """Sends one person one report, computed with that person's own rights. False when there is nothing to send."""
    db = sb.schema("reports")
    job = db.rpc("claim_sending", {}).execute().data
    if not job:
        return False
    error = None
    try:
        if not job["allowed"]:
            raise Refused("Ce rapport n'est plus partagé.")
        found = db.rpc("query", {"p_tenant": job["tenant_id"], "p_actor": job["user_id"], "p_definition": job["definition"], "p_entity": None, "p_limit": FILE}).execute().data
        if found["total_rows"] > FILE:
            raise Refused("Ce rapport dépasse 50 000 lignes.")
        content = workbook("rapport", [(c["label"], c["type"]) for c in found["columns"]], found["rows"]).body
        rows = found["total_rows"]
        text = "\n".join(["Bonjour,", "", f"Voici le rapport « {job['name']} » de {job['company']}, avec {rows} ligne{'s' if rows > 1 else ''}.",
                          "", f"Vous le recevez {HOW_OFTEN[job['frequency']]}. Pour changer ou arrêter cet envoi, ouvrez ce rapport dans CNG : {get_settings().app_url}"])
        name = re.sub(r"[^\w -]+", " ", job["name"]).strip()[:80] or "rapport"
        mail.send(settings, job["email"], " ".join(f"{job['name']} - {job['company']}".split())[:150], text, excel=(f"{name}.xlsx", content))
    except Refused as exc:
        error = str(exc)
    except APIError as exc:  # no longer allowed to read this data, or a column that no longer exists
        error = "Vous n'avez plus accès à ces données." if exc.code == "42501" else "Ce rapport ne peut plus être calculé."
    except Exception:
        log.exception("Report %s was not sent", job["id"])
        error = "L'envoi a échoué."
    db.rpc("finish_sending", {"p_id": job["id"], "p_error": error}).execute()
    return True


class Refused(Exception):
    pass
