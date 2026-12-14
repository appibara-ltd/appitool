import * as StoreReview from 'expo-store-review';

export function HistoryScreen({ sessionCount }) {
  useEffect(() => {
    if (sessionCount > 5) StoreReview.requestReview();
  }, [sessionCount]);
  return <History />;
}
