# Packages are resolved afresh by run.sh. No repository or developer
# configuration enters this image. Only the compatibility directory is sent.
FROM node:24-bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates git python3 && rm -rf /var/lib/apt/lists/* \
    && mkdir /results /tools && chown node:node /results /tools
USER node
WORKDIR /tools
COPY --chown=node:node harnesses.json ./
# Install separately so that a broken release cannot hide other harness results.
# No setup scripts run with the network enabled. Native launchers are initialized
# in the isolated runtime if their platform requires postinstall.
RUN python3 -c 'import json,subprocess; [subprocess.run(["npm","install","--ignore-scripts","--no-audit","--no-fund","--no-package-lock","--prefix",name,spec["package"]+"@latest"]) for name,spec in json.load(open("harnesses.json")).items() if "package" in spec]' \
    && npm cache clean --force
COPY *.py /tools/
RUN python3 schema.py
ENV HOME=/tmp/home CI=1 DISABLE_TELEMETRY=1 NO_COLOR=1
ENTRYPOINT ["python3","-u","/tools/probe.py"]
