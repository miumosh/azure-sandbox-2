"""API から情報を取得して Storage に置く (Flex Consumption 閉域検証用)

- fetch : タイマー (FETCH_SCHEDULE) で API_URL を叩き、結果を output コンテナーに JSON で保存
          送信は VNet 統合 -> Azure Firewall -> API、保存は Storage の PE 経由 (MI 認証)
- ping  : 受信 (PE) の疎通確認用。デプロイされているバージョンを返す
"""
import datetime
import json
import logging
import os

import azure.functions as func
import requests

BUILD_ID = "__BUILD_ID__"  # ビルド時に deploy.sh が置換 (どの Zip が動いているかの確認用)

app = func.FunctionApp()


@app.timer_trigger(arg_name="timer", schedule="%FETCH_SCHEDULE%", run_on_startup=False, use_monitor=False)
@app.blob_output(arg_name="out", path="%OUTPUT_CONTAINER%/{DateTime}.json", connection="AzureWebJobsStorage")
def fetch(timer: func.TimerRequest, out: func.Out[str]) -> None:
    url = os.environ["API_URL"]
    started = datetime.datetime.now(datetime.timezone.utc)
    try:
        resp = requests.get(url, timeout=15)
        body = {"status": resp.status_code, "data": resp.json() if resp.ok else resp.text[:1000]}
    except requests.RequestException as e:  # Firewall で落ちた場合などもファイルとして残す
        logging.exception("API 呼び出し失敗")
        body = {"status": None, "error": repr(e)}
    out.set(json.dumps({"fetched_at": started.isoformat(), "build_id": BUILD_ID, "url": url, **body}, ensure_ascii=False))
    logging.info("fetch done build_id=%s status=%s", BUILD_ID, body.get("status"))


@app.route(route="ping", auth_level=func.AuthLevel.ANONYMOUS, methods=["GET"])
def ping(req: func.HttpRequest) -> func.HttpResponse:
    return func.HttpResponse(
        json.dumps({"ok": True, "build_id": BUILD_ID, "requests": requests.__version__}),
        mimetype="application/json",
    )
