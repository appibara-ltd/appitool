import React, { useEffect, useState } from 'react';
import { TrialSwitch } from './TrialSwitch';

export function PaywallScreen({ config, navigation }) {
  const [closeVisible, setCloseVisible] = useState(false);
  const [trialOn, setTrialOn] = useState(true);

  useEffect(() => {
    const timer = setTimeout(() => setCloseVisible(true), config.closeSecs * 1000);
    return () => clearTimeout(timer);
  }, [config]);

  const onClose = () => {
    if (config.isPaywallExitOfferActive) navigation.navigate('ExitOffer');
    else navigation.goBack();
  };

  return (
    <Screen>
      {closeVisible && <CloseButton onPress={onClose} />}
      <TrialSwitch value={trialOn} onChange={setTrialOn} />
    </Screen>
  );
}
