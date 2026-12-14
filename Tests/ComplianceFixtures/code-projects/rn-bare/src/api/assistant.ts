export async function ask(prompt: string) {
  return fetch('https://api.openai.com/v1/chat/completions', { headers: { Authorization: 'Bearer sk-proj-AbCdEfGhIjKlMnOpQrStUvWx0123456789' } });
}
