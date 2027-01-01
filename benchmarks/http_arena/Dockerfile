FROM dart:3.13.3-sdk AS build

WORKDIR /app

COPY pubspec.yaml ./
RUN dart pub get

COPY bin ./bin
RUN dart pub get --offline && \
    dart compile exe bin/server.dart -o /app/server

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/server /app/server

ENV HOST=0.0.0.0
ENV PORT=8080
EXPOSE 8080

CMD ["/app/server"]
