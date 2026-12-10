// The subscription API accepts pages 1 through 1,000.
export const MAX_SUBSCRIPTION_PAGE = 1_000;

export function subscriptionPageNumber(input: string): number | null {
  const value = input.trim();
  if (!/^[0-9]{1,5}$/.test(value)) return null;
  const page = Number(value);
  return page >= 1 && page <= MAX_SUBSCRIPTION_PAGE ? page : null;
}
