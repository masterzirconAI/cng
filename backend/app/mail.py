"""Outgoing e-mail through any SMTP server."""
import smtplib
import ssl
from email.message import EmailMessage
from email.utils import formataddr, parseaddr

from .config import get_settings


def notification(items: list[dict], app_url: str) -> tuple[str, str]:
    """Subject and text of the message that groups a person's unread notifications."""
    subject = items[0]["title"] if len(items) == 1 else f"{len(items)} notifications dans CNG"
    lines, company = ["Bonjour,", ""], None
    for item in items:
        if item["company"] != company:
            company = item["company"]
            lines += [company]
        lines += [f"- {item['title']}" + (f" ({item['detail']})" if item["detail"] else "")]
        if item.get("target_id"):
            lines += [f"  {app_url}/?company={item['tenant_id']}&tab={item['tab']}&open={item['target_id']}"]
    lines += ["", f"Ouvrir CNG : {app_url}", "", "Pour ne plus recevoir ces messages, ouvrez Notifications dans CNG et décochez l'envoi par e-mail."]
    return " ".join(subject.split())[:150], "\n".join(lines)


def send(settings: dict, to: str, subject: str, text: str, *, sender: str = "", reply_to: str = "", copy: str = "", pdf: tuple[str, bytes] | None = None, excel: tuple[str, bytes] | None = None) -> None:
    """`settings` are those of the platform. Only the password comes from the environment.

    `sender` is the name of the company that writes. The address stays that of CNG, or the message would look forged."""
    host, port, user = settings["mail.host"], int(settings["mail.port"]), settings["mail.user"]
    if not host or not settings["mail.from"]:
        raise ValueError("The mail server or the sender is missing")
    message = EmailMessage()
    message["From"], message["To"], message["Subject"] = settings["mail.from"], to, subject
    if sender:
        message.replace_header("From", formataddr((" ".join(sender.split()), parseaddr(settings["mail.from"])[1])))
    else:
        message["Auto-Submitted"] = "auto-generated"
    if reply_to:
        message["Reply-To"] = reply_to
    if copy:
        message["Bcc"] = copy  # smtplib sends to it and removes the header
    message.set_content(text)
    if pdf:
        message.add_attachment(pdf[1], maintype="application", subtype="pdf", filename=pdf[0])
    if excel:
        message.add_attachment(excel[1], maintype="application", subtype="vnd.openxmlformats-officedocument.spreadsheetml.sheet", filename=excel[0])
    context = ssl.create_default_context()
    if settings["mail.security"] == "tls":
        server = smtplib.SMTP_SSL(host, port, timeout=20, context=context)
    else:
        server = smtplib.SMTP(host, port, timeout=20)
    with server:
        if settings["mail.security"] == "starttls":
            server.starttls(context=context)
        if user:
            server.login(user, get_settings().smtp_password.get_secret_value())
        server.send_message(message)
