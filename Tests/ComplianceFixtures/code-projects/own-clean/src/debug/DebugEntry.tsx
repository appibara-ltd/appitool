export function DebugEntry() {
  if (__DEV__) {
    return <Button title="Debug" onPress={() => DebugPanelController.open()} />;
  }
  return null;
}
