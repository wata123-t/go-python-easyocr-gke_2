# ステージ1: ビルド環境
FROM golang:1.26-alpine AS builder
WORKDIR /app

# 依存関係のコピーとダウンロード
COPY go.mod go.sum ./
RUN go mod download

# ソースコードをコピーしてコンパイル
COPY main.go .
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -o server .

# ステージ2: 実行用環境（極小のイメージ）
FROM alpine:3.19
RUN apk --no-cache add ca-certificates
WORKDIR /app

# ビルドしたバイナリだけをコピー
COPY --from=builder /app/server .

# ポート8080を開放
EXPOSE 8080

# サーバー起動
CMD ["./server"]
