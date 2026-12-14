import React, { useState } from 'react';
import { purchasePackage } from '../purchases';

export function PaywallFooter({ selected }) {
  const [loading, setLoading] = useState(false);

  const onBuy = async () => {
    setLoading(true);
    await purchasePackage(selected);
  };

  return (
    <Footer>
      <Pressable onPressIn={onBuy} disabled={loading}>
        <Label>Continue</Label>
      </Pressable>
    </Footer>
  );
}
