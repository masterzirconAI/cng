from fastapi import FastAPI
app = FastAPI(title="License Service", version="0.1.0")
@app.get("/health")
def health():
    return {"status": "ok", "service": "license-service"}
@app.get("/ready")
def ready():
    return {"status": "ready", "service": "license-service"}
