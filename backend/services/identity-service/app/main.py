from fastapi import FastAPI
app = FastAPI(title="Identity Service", version="0.1.0")
@app.get("/health")
def health():
    return {"status": "ok", "service": "identity-service"}
@app.get("/ready")
def ready():
    return {"status": "ready", "service": "identity-service"}
