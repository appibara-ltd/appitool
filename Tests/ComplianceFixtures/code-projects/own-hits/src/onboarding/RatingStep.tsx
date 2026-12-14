import * as StoreReview from 'expo-store-review';

export function RatingStep({ onNext }) {
  const ask = async () => {
    await StoreReview.requestReview();
    onNext();
  };
  return <Step title="Enjoying Habit Coach?" onContinue={ask} />;
}
