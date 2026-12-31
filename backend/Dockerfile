# The API and the worker: same image, another command. Ubuntu 24.04 brings Python 3.12 and Tesseract.
# Backups need the PostgreSQL 17 client, which comes from the PostgreSQL project.
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates python3-venv tesseract-ocr tesseract-ocr-fra tzdata postgresql-common \
    && /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y && apt-get install -y --no-install-recommends postgresql-client-17 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
RUN python3 -m venv /venv && useradd --system --no-create-home cng
ENV PATH=/venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
# The address of a signer comes from the proxy in front, when it is on a private network.
ENV FORWARDED_ALLOW_IPS=127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app app
USER cng
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
