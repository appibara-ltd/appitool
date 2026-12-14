export const isSecretMenuOn = true;

export function openSecretMenu(navigation) {
  if (isSecretMenuOn) navigation.navigate('SecretMenu');
}
