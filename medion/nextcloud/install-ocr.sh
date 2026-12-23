#!/bin/sh
# Installs OCRmyPDF + Tesseract (eng, deu) into the stock nextcloud image, then hands off
# to the real entrypoint. Lets us run the official image, so Watchtower can update it.
# Packages are lost on each recreate (e.g. after a Watchtower update) and reinstalled here.
if ! command -v ocrmypdf >/dev/null 2>&1; then
    echo "install-ocr: installing ocrmypdf + tesseract"
    if apt-get update && apt-get install -y --no-install-recommends \
            ocrmypdf tesseract-ocr tesseract-ocr-eng tesseract-ocr-deu; then
        apt-get clean && rm -rf /var/lib/apt/lists/*
    else
        # don't keep Nextcloud down just because a mirror is unreachable
        echo "install-ocr: WARNING install failed, workflow_ocr will not work until next restart" >&2
    fi
fi
exec "$@"
