# syntax=docker/dockerfile:1
FROM node:22.14.0-alpine3.21 AS build
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev --ignore-scripts && npm cache clean --force
COPY src ./src

FROM node:22.14.0-alpine3.21 AS runtime
ENV NODE_ENV=production PORT=8080 LOG_LEVEL=info ENVIRONMENT=production
WORKDIR /app
RUN addgroup -S -g 10001 app && adduser -S -u 10001 -G app app
COPY --from=build --chown=app:app /app/package.json ./package.json
COPY --from=build --chown=app:app /app/src ./src
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 CMD ["node", "-e", "fetch('http://127.0.0.1:'+(process.env.PORT||8080)+'/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
LABEL org.opencontainers.image.title="devops-task-service" \
      org.opencontainers.image.description="Small observable web service for DevOps task" \
      org.opencontainers.image.version="1.0.0" \
      org.opencontainers.image.source="https://github.com/REPLACE_WITH_OWNER/devops-task-service"
CMD ["node", "src/server.js"]
