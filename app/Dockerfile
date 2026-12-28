# Build stage: install dependencies into their own virtual environment.
FROM python:3.13.18-slim-trixie AS build
COPY requirements.txt .
RUN python -m venv /venv && /venv/bin/pip install --no-cache-dir -r requirements.txt \
    && /venv/bin/pip uninstall -y pip

# Runtime stage: only the environment and the application.
FROM python:3.13.18-slim-trixie
# The running app installs nothing, so drop pip and the libraries bundled in it.
RUN python -m pip uninstall -y pip
ENV PATH=/venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
COPY --from=build /venv /venv
COPY config.py main.py ./
COPY static ./static
USER 10001:10001
EXPOSE 8000
# Open streams get 50 seconds to finish on shutdown.
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--timeout-graceful-shutdown", "50"]
