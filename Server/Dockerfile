FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PYTHONPATH=/app \
    MW_DATA_DIR=/app/data \
    MW_CALENDARS_DIR=/app/calendars

WORKDIR /app

RUN groupadd --system --gid 10001 marketwrist && \
    useradd --system --uid 10001 --gid marketwrist --home-dir /app --shell /sbin/nologin marketwrist

COPY requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

COPY app /app/app
RUN mkdir -p /app/data /app/calendars && chown -R marketwrist:marketwrist /app

USER marketwrist

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3)" || exit 1

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--proxy-headers"]
