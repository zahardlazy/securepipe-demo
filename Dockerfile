FROM python:3.11-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app/app.py .

# run unprivileged; /app stays writable for the demo's sqlite file
RUN useradd --system --uid 10001 --no-create-home app && chown app /app
USER 10001

EXPOSE 5000

CMD ["python", "app.py"]
