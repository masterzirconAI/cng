# The API and the worker: same image, another command. Ubuntu 24.04 brings Python 3.12 and Tesseract.
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates python3-venv tesseract-ocr tesseract-ocr-fra tzdata && rm -rf /var/lib/apt/lists/*
WORKDIR /app
RUN python3 -m venv /venv && useradd --system --no-create-home cng
ENV PATH=/venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app app
USER cng
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
