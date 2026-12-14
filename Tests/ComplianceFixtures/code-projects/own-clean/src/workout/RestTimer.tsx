export function RestTimer() {
  const [secondsLeft, setSecondsLeft] = useState(90);
  return <Countdown seconds={secondsLeft} />;
}
