import { api } from '../api';

export async function submitCode(code: string) {
  const result = await api.redeemPromoCode(code);
  return result.unlocked;
}
