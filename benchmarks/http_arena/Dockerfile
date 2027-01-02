FROM dart:3.13.3-sdk AS build

WORKDIR /app

COPY pubspec.yaml pubspec.lock* ./
RUN dart pub get

COPY bin ./bin
RUN dart pub get --offline && \
    dart compile exe bin/server.dart -o /app/server

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/server /app/server

ENV HOST=0.0.0.0
ENV PORT=8080
ENV TLS_PORT=8081
ENV DATASET_PATH=/data/dataset.json
ENV STATIC_DIR=/data/static
ENV TLS_CERT=/certs/server.crt
ENV TLS_KEY=/certs/server.key
EXPOSE 8080 8081

CMD ["/app/server"]
