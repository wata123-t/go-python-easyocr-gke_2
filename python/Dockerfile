# 1. 安定性と軽量さを兼ね備えたスリム版を採用
FROM python:3.11-slim

# 2. EasyOCR（OpenCV）に必要な最低限のOSライブラリをインストール
RUN apt-get update && apt-get install -y --no-install-recommends \
    libgl1 \
    libglx-mesa0 \
    libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# 3. 先にrequirements.txtをコピーしてレイヤーキャッシュを効かせる
COPY requirements.txt .

# 🌟 4. コスト削減の要：CPU専用のPyTorchを明示してインストール（サイズを半分以下に）
#RUN pip install --no-cache-dir torch torchvision --index-url https://pytorch.org && \
RUN pip install --no-cache-dir torch torchvision --index-url https://download.pytorch.org/whl/cpu && \
    pip install --no-cache-dir -r requirements.txt

# 🌟 5. モデルの同梱：あらかじめコンテナ内にダウンロードして配置する
# EasyOCRが内部で参照するディレクトリ（~/.EasyOCR/model/）をあらかじめ作成
RUN mkdir -p /root/.EasyOCR/model

# 英語(english)と日本語(japanese)の最新モデルをビルド時に直接ダウンロード
# ※2026年現在のEasyOCR推奨URL（GitHub）から直接取得して容量削減
ADD https://github.com/JaidedAI/EasyOCR/releases/download/v1.3/english_g2.zip /root/.EasyOCR/model/
ADD https://github.com /root/.EasyOCR/model/
ADD https://github.com/JaidedAI/EasyOCR/releases/download/pre-v1.1.6/craft_mlt_25k.zip /root/.Easy

# ソースコードのコピー
COPY worker.py .

CMD ["python", "worker.py"]
