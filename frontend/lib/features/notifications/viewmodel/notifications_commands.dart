/// What the user can do with the bell, the banners and the pop-up that lists
/// every notification.
abstract interface class NotificationsCommands {
  /// Opens the pop-up, which shows every notification, also those whose banner
  /// is closed.
  void openPopup();

  /// Closes the pop-up. What it showed as over leaves the list. Does nothing
  /// while the pop-up is closed.
  void closePopup();

  /// Closes the pop-up and goes where the notification [id] leads. Does
  /// nothing when it leads nowhere or has gone.
  void openItem(String id);

  /// Closes the banner of the notification [id], which stays in the pop-up.
  /// Does nothing when it has no banner.
  void dismissBanner(String id);

  /// Does what [dismissBanner] does for each banner behind the one shown.
  void dismissMoreBanners();
}
