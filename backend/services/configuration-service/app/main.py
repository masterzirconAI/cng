from fastapi import FastAPI
app = FastAPI(title="Configuration Service", version="0.1.0")
@app.get("/health")
def health():
    return {"status": "ok", "service": "configuration-service"}
@app.get("/ready")
def ready():
    return {"status": "ready", "service": "configuration-service"}
