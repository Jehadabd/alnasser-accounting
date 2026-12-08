# رسائل المالك — المحرك + تطبيق الويب في حاوية واحدة
FROM node:22-slim
# Git مطلوب مرة واحدة: إحدى مكتبات واتساب تُثبَّت من GitHub
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY . .
ENV STATE_DIR=/app/data
EXPOSE 8080
CMD ["node", "server.js"]
