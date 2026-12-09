# رسائل المالك — المحرك + تطبيق الويب في حاوية واحدة
# يعمل كما هو على Hostless و Suga وأي استضافة Docker أخرى (يبنيانه من مستودع GitHub).
FROM node:22-slim
# Git مطلوب مرة واحدة: إحدى مكتبات واتساب تُثبَّت من GitHub
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY . .
# المستخدم 1000 (node) لا root: المجلد يجب أن يكون له
RUN mkdir -p /app/data && chown -R node:node /app
USER node
ENV STATE_DIR=/app/data
# الاستضافات المجانية 256–512MB: سقف لذاكرة Node يترك هامشاً لـ ffmpeg (تحويل البصمات)
ENV NODE_OPTIONS=--max-old-space-size=150
ENV PORT=8080
EXPOSE 8080
# البوابة: حساب مستقل لكل جهاز، كل حساب عملية server.js خاصة به (حدّ الحسابات MAX_ACCOUNTS، افتراضياً 3)
CMD ["node", "gateway.js"]
