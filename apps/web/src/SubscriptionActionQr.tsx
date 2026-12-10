import { useId, useState } from "react";
import qrcode from "qrcode-generator";
import { safeActionUrl } from "./subscriptionAction";

/** Same bounded HTTPS handoff as native. URL serialization makes the QR payload ASCII. */
export function actionQrUrl(input: string): URL | null {
  const href = safeActionUrl(input);
  if (!href || href.length > 768 || /[^\x21-\x7e]/.test(href)) return null;
  const url = new URL(href);
  return url.protocol === "https:" && url.port !== "0" ? url : null;
}

/** Render only a numeric QR matrix. The payload never becomes markup or a network request. */
export function actionQrMatrix(url: URL) {
  const matrix = qrcode(0, "M");
  matrix.addData(url.href, "Byte");
  matrix.make();
  const cells = matrix.getModuleCount();
  const margin = 4;
  const runs: string[] = [];
  for (let row = 0; row < cells; row++) {
    for (let column = 0; column < cells;) {
      const start = column;
      if (!matrix.isDark(row, column)) { column++; continue; }
      while (++column < cells && matrix.isDark(row, column)) { /* continue horizontal run */ }
      const length = column - start;
      runs.push("M" + (start + margin) + " " + (row + margin) + "h" + length + "v1h-" + length + "z");
    }
  }
  return {size: cells + margin * 2, path: runs.join("")};
}

export default function SubscriptionActionQr({href}: {href: string}) {
  const id = useId();
  const [shown, setShown] = useState<{href: string; size: number; path: string} | null>(null);
  const [error, setError] = useState(false);
  const url = actionQrUrl(href);
  if (!url) return null;
  const matrix = shown?.href === url.href ? shown : null;
  return <div className="action-qr">
    <button type="button" aria-expanded={matrix !== null} aria-controls={id}
      onClick={() => {
        setError(false);
        if (matrix) { setShown(null); return; }
        try { setShown({href: url.href, ...actionQrMatrix(url)}); }
        catch { setError(true); }
      }}>{matrix ? "隐藏站点二维码" : "显示站点二维码"}</button>
    <div id={id} hidden={!matrix}>
      {matrix && <>
        <p>用另一台设备扫码打开：<strong>{url.host}</strong></p>
        <svg role="img" aria-label="站点网页二维码" className="action-qr-image"
          viewBox={"0 0 " + matrix.size + " " + matrix.size} shapeRendering="crispEdges">
          <rect width={matrix.size} height={matrix.size} fill="#fff" />
          <path d={matrix.path} fill="#000" />
        </svg>
        <p className="hint">二维码包含当前链接。请确认域名，不要分享含登录信息的二维码。</p>
      </>}
    </div>
    {error && <p className="hint">二维码无法生成，可以手动打开站点网页。</p>}
  </div>;
}
