# رسائل المالك — المحرك + تطبيق الويب في حاوية واحدة
# يعمل كما هو على Hugging Face Spaces (Docker) وعلى أي استضافة Docker أخرى.
FROM node:22-slim
# Git مطلوب مرة واحدة: إحدى مكتبات واتساب تُثبَّت من GitHub
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY . .
# المستخدم 1000 (node): Hugging Face يشغّل الحاويات به، فالمجلد يجب أن يكون له
RUN mkdir -p /app/data && chown -R node:node /app
USER node
ENV STATE_DIR=/app/data
ENV PORT=8080
EXPOSE 8080
CMD ["node", "server.js"]
