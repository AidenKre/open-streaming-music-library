/// What a button says that plays the whole library in a random order. Offline
/// that is only what is on this device.
String shuffleLibraryLabel({required bool isOffline}) =>
    isOffline ? 'Shuffle downloaded' : 'Shuffle library';
