"""Outgoing e-mail through any SMTP server."""
import smtplib
import ssl
from email.message import EmailMessage

from .config import Settings


def notification(items: list[dict], app_url: str) -> tuple[str, str]:
    """Subject and text of the message that groups a person's unread notifications."""
    subject = items[0]["title"] if len(items) == 1 else f"{len(items)} notifications dans CNG"
    lines, company = ["Bonjour,", ""], None
    for item in items:
        if item["company"] != company:
            company = item["company"]
            lines += [company]
        lines += [f"- {item['title']}" + (f" ({item['detail']})" if item["detail"] else "")]
    lines += ["", f"Ouvrir CNG : {app_url}", "", "Pour ne plus recevoir ces messages, ouvrez Notifications dans CNG et décochez l'envoi par e-mail."]
    return " ".join(subject.split())[:150], "\n".join(lines)


def send(settings: Settings, to: str, subject: str, text: str) -> None:
    message = EmailMessage()
    message["From"], message["To"], message["Subject"] = settings.smtp_from, to, subject
    message["Auto-Submitted"] = "auto-generated"
    message.set_content(text)
    context = ssl.create_default_context()
    if settings.smtp_security == "tls":
        server = smtplib.SMTP_SSL(settings.smtp_host, settings.smtp_port, timeout=20, context=context)
    else:
        server = smtplib.SMTP(settings.smtp_host, settings.smtp_port, timeout=20)
    with server:
        if settings.smtp_security == "starttls":
            server.starttls(context=context)
        if settings.smtp_user:
            server.login(settings.smtp_user, settings.smtp_password.get_secret_value())
        server.send_message(message)
