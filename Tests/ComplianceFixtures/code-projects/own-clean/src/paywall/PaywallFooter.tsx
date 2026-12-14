import React, { useState } from 'react';
import { purchasePackage } from '../purchases';

export function PaywallFooter({ selected }) {
  const [pressed, setPressed] = useState(false);

  const onPressHighlight = () => {
    setPressed(true);
  };

  const onBuy = async () => {
    await purchasePackage(selected);
  };

  return (
    <Footer>
      <Pressable onPressIn={onPressHighlight} onPress={onBuy}>
        <Label highlighted={pressed}>Continue</Label>
      </Pressable>
    </Footer>
  );
}
