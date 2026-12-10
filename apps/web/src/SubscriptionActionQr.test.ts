import { expect, it } from "vitest";
import { actionQrMatrix, actionQrUrl } from "./SubscriptionActionQr";

it("keeps the exact serialized HTTPS navigation target, including IPv6 and encoded state", () => {
  const url = actionQrUrl("https://[2001:db8::1]:8443/验证?state=a%2Bb%20c");
  expect(url?.host).toBe("[2001:db8::1]:8443");
  expect(url?.href).toBe("https://[2001:db8::1]:8443/%E9%AA%8C%E8%AF%81?state=a%2Bb%20c");
  const matrix = actionQrMatrix(url!);
  expect(matrix.size).toBeGreaterThan(29);
  expect(matrix.path).toMatch(/^(?:M\d+ \d+h\d+v1h-\d+z)+$/);
  expect(matrix.path).not.toContain("state");
});

it("rejects non-HTTPS, credentialed, malformed and oversized links for QR handoff", () => {
  for (const value of ["http://example.org/", "https://u:p@example.org/", "https://example.org:0/",
    "javascript:alert(1)", "https://example.org/a b", "https://example.org:99999/",
    "https://example.org/" + "a".repeat(769), "https://example.org/" + "字".repeat(100)]) {
    expect(actionQrUrl(value)).toBeNull();
  }
  const base = "https://example.org/";
  const url = actionQrUrl(base + "a".repeat(768 - base.length));
  expect(url?.href).toHaveLength(768);
  expect(actionQrMatrix(url!).size).toBeGreaterThan(90);
});
