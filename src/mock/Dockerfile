# Image of the mock HES/MDMS (design doc 6.1; T-17). Built by infra/scripts/postdeploy/3b-mock-image.ps1 from a staged
# context: wheels/ (the ama17_data wheel, T-63), requirements.txt, ama17_mock/ and scenarios/. No certificate, key or
# setting is copied in; credentials are read from the mock Key Vault at run time.
FROM python:3.13-slim

ARG GENERATOR_VERSION
LABEL org.opencontainers.image.title="ama17-mock" \
      ama17.generator.version="${GENERATOR_VERSION}"
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    AMA17_GENERATOR_VERSION="${GENERATOR_VERSION}"

WORKDIR /app
COPY wheels/ /tmp/wheels/
COPY requirements.txt .
RUN pip install --no-cache-dir /tmp/wheels/*.whl -r requirements.txt && rm -rf /tmp/wheels
COPY ama17_mock/ ama17_mock/
COPY scenarios/ scenarios/

RUN useradd --system --uid 10001 app
USER 10001
ENTRYPOINT ["python", "-m", "ama17_mock"]
