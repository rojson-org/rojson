FROM golang:1.26-alpine AS build
WORKDIR /app
COPY . .
RUN CGO_ENABLED=0 go build -mod=mod -trimpath -ldflags="-s -w" -o /out/ ./server ./client

FROM scratch
COPY --from=build /out/ /
USER 65532:65532
EXPOSE 8000
CMD ["/server"]
