FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    AVATAR_QA_HOST=0.0.0.0 \
    AVATAR_QA_PORT=8000

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py voice_session.py knowledge.py search_backend.py catalog.py instructions.md sources.json ./
COPY static ./static

RUN useradd --uid 10001 --no-create-home appuser
USER 10001

EXPOSE 8000
CMD ["python", "app.py"]
