export function OfferBanner() {
  const [secondsLeft, setSecondsLeft] = useState(600);
  return <Banner text={`Offer ends in ${secondsLeft}s`} />;
}
