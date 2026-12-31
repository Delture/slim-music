import Cocoa
import FlutterMacOS
import MediaPlayer

@main
class AppDelegate: FlutterAppDelegate {
  private(set) var isQuitting = false

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !isQuitting && !flag, let window = currentMainWindow() {
      if let integration = window.desktopIntegration {
        integration.showMainWindow()
      } else {
        if window.isMiniaturized {
          window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
      }
    }
    return true
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    isQuitting = true
    currentMainWindow()?.desktopIntegration?.shutdown()
    return .terminateNow
  }

  override func applicationWillTerminate(_ notification: Notification) {
    currentMainWindow()?.desktopIntegration?.shutdown()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  private func currentMainWindow() -> MainFlutterWindow? {
    if let window = mainFlutterWindow as? MainFlutterWindow {
      return window
    }
    return NSApp.windows.compactMap { $0 as? MainFlutterWindow }.first
  }
}

final class DesktopIntegration: NSObject, FlutterStreamHandler {
  private static let methodChannelName = "dev.slimmusic.app/desktop"
  private static let eventChannelName = "dev.slimmusic.app/desktop/events"
  private static let maxArtworkBytes = 4 * 1024 * 1024
  private static let maxArtworkCacheCount = 16
  private static let artworkTimeout: TimeInterval = 10

  private weak var window: MainFlutterWindow?
  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel

  private var eventSink: FlutterEventSink?
  private var isShutdown = false
  private var hasStarted = false
  private var lastReportedMaximized: Bool

  private var statusItem: NSStatusItem?
  private var trayMenu: NSMenu?

  private let nowPlayingInfoCenter = MPNowPlayingInfoCenter.default()
  private let commandCenter = MPRemoteCommandCenter.shared()
  private var commandBindingsActive = false
  private var playCommandToken: Any?
  private var pauseCommandToken: Any?
  private var togglePlayPauseCommandToken: Any?
  private var nextTrackCommandToken: Any?
  private var previousTrackCommandToken: Any?
  private var changePlaybackPositionCommandToken: Any?

  private var currentSnapshot: MediaSnapshot?
  private var currentTrackId: String?
  private var currentArtworkUri: String?
  private var currentArtwork: MPMediaItemArtwork?
  private var artworkRequested = false
  private var artworkGeneration: Int = 0
  private var artworkTask: URLSessionDataTask?
  private var artworkSession: URLSession?
  private let artworkQueue = DispatchQueue(label: "dev.slimmusic.app.artwork", qos: .utility)
  private var artworkCache: [String: MPMediaItemArtwork] = [:]
  private var artworkCacheOrder: [String] = []

  init(window: MainFlutterWindow, flutterViewController: FlutterViewController) {
    self.window = window
    let messenger = flutterViewController.engine.binaryMessenger
    self.methodChannel = FlutterMethodChannel(
      name: DesktopIntegration.methodChannelName,
      binaryMessenger: messenger
    )
    self.eventChannel = FlutterEventChannel(
      name: DesktopIntegration.eventChannelName,
      binaryMessenger: messenger
    )
    self.lastReportedMaximized = window.isZoomed
    super.init()

    self.methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "UNAVAILABLE", message: "桌面集成不可用", details: nil))
        return
      }
      self.handleMethodCall(call, result: result)
    }
    self.eventChannel.setStreamHandler(self)
    self.configureRemoteCommands()
  }

  func start() {
    onMain { [weak self] in
      guard let self = self, !self.hasStarted, !self.isShutdown else { return }
      self.hasStarted = true
      self.setupStatusItem()
    }
  }

  func handleWindowMaximized(_ value: Bool) {
    onMain { [weak self] in
      guard let self = self, !self.isShutdown else { return }
      guard value != self.lastReportedMaximized else { return }
      self.lastReportedMaximized = value
      self.emitEventOnMain([
        "type": "windowMaximized",
        "value": value,
      ])
    }
  }

  func showMainWindow() {
    onMain { [weak self] in
      guard let self = self, !self.isShutdown, let window = self.window else { return }
      if window.isMiniaturized {
        window.deminiaturize(nil)
      }
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  func shutdown() {
    onMain { [weak self] in
      self?.shutdownOnMain()
    }
  }

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    onMain { [weak self] in
      guard let self = self, !self.isShutdown else { return }
      self.eventSink = events
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    onMain { [weak self] in
      self?.eventSink = nil
    }
    return nil
  }

  // MARK: - Method channel

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if Thread.isMainThread {
      handleMethodCallOnMain(call, result: result)
    } else {
      DispatchQueue.main.async { [weak self] in
        guard let self = self else {
          result(FlutterError(code: "UNAVAILABLE", message: "桌面集成不可用", details: nil))
          return
        }
        self.handleMethodCallOnMain(call, result: result)
      }
    }
  }

  private func handleMethodCallOnMain(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getAppVersion":
      if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
         !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        result(version)
      } else {
        result(FlutterError(code: "APP_VERSION_UNAVAILABLE", message: "无法读取应用版本号", details: nil))
      }

    case "pickFolder":
      pickFolder(result: result)

    case "openExternalUrl":
      let args = call.arguments as? [String: Any]
      if let url = validatedExternalURL(args?["url"]) {
        result(NSWorkspace.shared.open(url))
      } else {
        result(false)
      }

    case "updateSystemMedia":
      if let args = call.arguments as? [String: Any] {
        updateSystemMedia(args)
      }
      result(nil)

    case "clearSystemMedia":
      clearSystemMedia()
      result(nil)

    case "startDragging":
      if let event = NSApp.currentEvent,
         let window = self.window,
         event.type == .leftMouseDown || event.type == .leftMouseDragged {
        window.performDrag(with: event)
      }
      result(nil)

    case "minimize":
      self.window?.miniaturize(nil)
      result(nil)

    case "toggleMaximize":
      self.window?.zoom(nil)
      result(nil)

    case "isMaximized":
      result(self.window?.isZoomed ?? false)

    case "hideToTray":
      self.window?.orderOut(nil)
      result(nil)

    case "showWindow":
      showMainWindow()
      result(nil)

    case "quitApp":
      result(nil)
      NSApp.terminate(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func pickFolder(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if let window = self.window, window.isVisible {
      panel.beginSheetModal(for: window) { [weak self] response in
        guard let self = self else {
          result(FlutterError(code: "UNAVAILABLE", message: "桌面集成不可用", details: nil))
          return
        }
        self.completeFolderPick(response: response, url: panel.url, result: result)
      }
    } else {
      let response = panel.runModal()
      completeFolderPick(response: response, url: panel.url, result: result)
    }
  }

  private func completeFolderPick(
    response: NSApplication.ModalResponse,
    url: URL?,
    result: @escaping FlutterResult
  ) {
    if response == .OK {
      guard let path = url?.path, !path.isEmpty else {
        result(FlutterError(code: "FOLDER_PICK_FAILED", message: "无法读取所选文件夹路径", details: nil))
        return
      }
      result(path)
    } else if response == .cancel {
      result(nil)
    } else {
      result(FlutterError(code: "FOLDER_PICK_FAILED", message: "打开文件夹选择器失败", details: nil))
    }
  }

  private func validatedExternalURL(_ value: Any?) -> URL? {
    guard let raw = value as? String, !raw.isEmpty, raw.utf8.count <= 4096 else {
      return nil
    }
    for scalar in raw.unicodeScalars {
      if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespaces.contains(scalar) {
        return nil
      }
    }
    guard let components = URLComponents(string: raw),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = components.host,
          !host.isEmpty,
          let url = components.url,
          let urlScheme = url.scheme?.lowercased(),
          urlScheme == scheme else {
      return nil
    }
    return url
  }

  // MARK: - Events

  private func emitMediaCommand(_ command: String, positionMs: Int? = nil) {
    var payload: [String: Any] = [
      "type": "mediaCommand",
      "command": command,
    ]
    if command == "seek" {
      payload["positionMs"] = max(0, positionMs ?? 0)
    } else if let positionMs = positionMs {
      payload["positionMs"] = positionMs
    } else {
      payload["positionMs"] = NSNull()
    }
    emitEvent(payload)
  }

  private func emitEvent(_ payload: [String: Any]) {
    onMain { [weak self] in
      self?.emitEventOnMain(payload)
    }
  }

  private func emitEventOnMain(_ payload: [String: Any]) {
    guard !isShutdown, let sink = eventSink else { return }
    sink(payload)
  }

  private func onMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async {
        work()
      }
    }
  }

  // MARK: - Tray

  private func setupStatusItem() {
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      if let image = NSImage(named: "TrayTemplate") {
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        button.image = image
      }
      button.imagePosition = .imageOnly
      button.toolTip = "SlimMusic"
      button.target = self
      button.action = #selector(statusItemClicked(_:))
      _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    let menu = NSMenu()
    menu.addItem(makeMenuItem(title: "显示窗口", action: #selector(showWindowFromTray)))
    menu.addItem(makeMenuItem(title: "播放 / 暂停", action: #selector(togglePlayPauseFromTray)))
    menu.addItem(makeMenuItem(title: "上一首", action: #selector(previousTrackFromTray)))
    menu.addItem(makeMenuItem(title: "下一首", action: #selector(nextTrackFromTray)))
    menu.addItem(NSMenuItem.separator())
    menu.addItem(makeMenuItem(title: "退出 SlimMusic", action: #selector(quitFromTray)))
    trayMenu = menu
    statusItem = item
  }

  private func makeMenuItem(title: String, action: Selector) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    return item
  }

  @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
    guard let event = NSApp.currentEvent else { return }
    switch event.type {
    case .rightMouseUp:
      if let menu = trayMenu {
        let button = statusItem?.button ?? sender
        _ = menu.popUp(
          positioning: nil,
          at: NSPoint(x: 0, y: button.bounds.height + 4),
          in: button
        )
      }
    case .leftMouseUp:
      toggleWindowVisibility()
    default:
      break
    }
  }

  private func toggleWindowVisibility() {
    guard let window = window else { return }
    if window.isVisible && !window.isMiniaturized && NSApp.isActive {
      window.orderOut(nil)
    } else {
      showMainWindow()
    }
  }

  @objc private func showWindowFromTray() {
    showMainWindow()
  }

  @objc private func togglePlayPauseFromTray() {
    emitMediaCommand("toggle")
  }

  @objc private func previousTrackFromTray() {
    emitMediaCommand("previous")
  }

  @objc private func nextTrackFromTray() {
    emitMediaCommand("next")
  }

  @objc private func quitFromTray() {
    NSApp.terminate(nil)
  }

  // MARK: - System media

  private func configureRemoteCommands() {
    bindRemoteCommands()
    commandCenter.playCommand.isEnabled = true
    commandCenter.pauseCommand.isEnabled = true
    commandCenter.togglePlayPauseCommand.isEnabled = true
    commandCenter.changePlaybackPositionCommand.isEnabled = true
    commandCenter.nextTrackCommand.isEnabled = false
    commandCenter.previousTrackCommand.isEnabled = false
  }

  private func bindRemoteCommands() {
    guard !commandBindingsActive else { return }
    commandBindingsActive = true
    playCommandToken = commandCenter.playCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
      self?.emitMediaCommand("play")
      return .success
    }
    pauseCommandToken = commandCenter.pauseCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
      self?.emitMediaCommand("pause")
      return .success
    }
    togglePlayPauseCommandToken = commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
      self?.emitMediaCommand("toggle")
      return .success
    }
    nextTrackCommandToken = commandCenter.nextTrackCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
      self?.emitMediaCommand("next")
      return .success
    }
    previousTrackCommandToken = commandCenter.previousTrackCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
      self?.emitMediaCommand("previous")
      return .success
    }
    changePlaybackPositionCommandToken = commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event -> MPRemoteCommandHandlerStatus in
      guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      let rawTime = positionEvent.positionTime
      let seconds = rawTime.isFinite ? rawTime : 0
      let positionMs = max(0, Int64((seconds * 1000.0).rounded()))
      self?.emitMediaCommand("seek", positionMs: Int(positionMs))
      return .success
    }
  }

  private func unbindRemoteCommands() {
    if let token = playCommandToken {
      commandCenter.playCommand.removeTarget(token)
      playCommandToken = nil
    }
    if let token = pauseCommandToken {
      commandCenter.pauseCommand.removeTarget(token)
      pauseCommandToken = nil
    }
    if let token = togglePlayPauseCommandToken {
      commandCenter.togglePlayPauseCommand.removeTarget(token)
      togglePlayPauseCommandToken = nil
    }
    if let token = nextTrackCommandToken {
      commandCenter.nextTrackCommand.removeTarget(token)
      nextTrackCommandToken = nil
    }
    if let token = previousTrackCommandToken {
      commandCenter.previousTrackCommand.removeTarget(token)
      previousTrackCommandToken = nil
    }
    if let token = changePlaybackPositionCommandToken {
      commandCenter.changePlaybackPositionCommand.removeTarget(token)
      changePlaybackPositionCommandToken = nil
    }
    commandBindingsActive = false
  }

  private func disableAllMediaCommands() {
    commandCenter.playCommand.isEnabled = false
    commandCenter.pauseCommand.isEnabled = false
    commandCenter.togglePlayPauseCommand.isEnabled = false
    commandCenter.nextTrackCommand.isEnabled = false
    commandCenter.previousTrackCommand.isEnabled = false
    commandCenter.changePlaybackPositionCommand.isEnabled = false
  }

  private func updateSystemMedia(_ arguments: [String: Any]) {
    let snapshot = MediaSnapshot(map: arguments)
    let trackChanged = currentTrackId != snapshot.id
    let artworkChanged = currentArtworkUri != snapshot.artworkUri
    if trackChanged || artworkChanged {
      artworkGeneration &+= 1
      artworkTask?.cancel()
      artworkTask = nil
      currentTrackId = snapshot.id
      currentArtworkUri = snapshot.artworkUri
      currentArtwork = nil
      artworkRequested = false
      if let uri = snapshot.artworkUri, let cached = cachedArtwork(for: uri) {
        currentArtwork = cached
        artworkRequested = true
      }
    }
    currentSnapshot = snapshot
    applyNowPlayingInfo(snapshot)
    if let uri = snapshot.artworkUri, !artworkRequested {
      artworkRequested = true
      startArtworkLoad(uri: uri, generation: artworkGeneration)
    }
  }

  private func applyNowPlayingInfo(_ snapshot: MediaSnapshot) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        self?.applyNowPlayingInfo(snapshot)
      }
      return
    }
    guard !isShutdown else { return }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: snapshot.title,
      MPMediaItemPropertyArtist: snapshot.artist,
      MPMediaItemPropertyAlbumTitle: snapshot.album,
      MPMediaItemPropertyPlaybackDuration: Double(snapshot.durationMs) / 1000.0,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(snapshot.positionMs) / 1000.0,
      MPNowPlayingInfoPropertyPlaybackRate: (snapshot.playing && !snapshot.buffering) ? 1.0 : 0.0,
    ]
    if let artwork = currentArtwork {
      info[MPMediaItemPropertyArtwork] = artwork
    }
    nowPlayingInfoCenter.nowPlayingInfo = info
    nowPlayingInfoCenter.playbackState = snapshot.playing ? .playing : .paused
    commandCenter.playCommand.isEnabled = true
    commandCenter.pauseCommand.isEnabled = true
    commandCenter.togglePlayPauseCommand.isEnabled = true
    commandCenter.changePlaybackPositionCommand.isEnabled = true
    commandCenter.nextTrackCommand.isEnabled = snapshot.canNext
    commandCenter.previousTrackCommand.isEnabled = snapshot.canPrevious
  }

  private func clearSystemMedia() {
    artworkGeneration &+= 1
    artworkTask?.cancel()
    artworkTask = nil
    currentTrackId = nil
    currentArtworkUri = nil
    currentArtwork = nil
    artworkRequested = false
    currentSnapshot = nil
    nowPlayingInfoCenter.nowPlayingInfo = nil
    nowPlayingInfoCenter.playbackState = .stopped
    disableAllMediaCommands()
  }

  // MARK: - Artwork

  private enum ArtworkSource {
    case remote(URL)
    case file(URL)
  }

  private func parseArtworkSource(_ raw: String) -> ArtworkSource? {
    if raw.hasPrefix("/") {
      return .file(URL(fileURLWithPath: raw))
    }
    guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else {
      return nil
    }
    switch scheme {
    case "https":
      guard let host = url.host, !host.isEmpty else { return nil }
      return .remote(url)
    case "file":
      guard url.isFileURL else { return nil }
      return .file(url)
    default:
      return nil
    }
  }

  private func startArtworkLoad(uri: String, generation: Int) {
    guard let source = parseArtworkSource(uri) else { return }
    switch source {
    case .remote(let url):
      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      request.timeoutInterval = DesktopIntegration.artworkTimeout
      request.cachePolicy = .reloadIgnoringLocalCacheData
      let task = artworkURLSession().dataTask(with: request) { [weak self] data, response, error in
        guard error == nil else { return }
        guard let httpResponse = response as? HTTPURLResponse else { return }
        guard httpResponse.statusCode >= 200 && httpResponse.statusCode < 300 else { return }
        if httpResponse.expectedContentLength > Int64(DesktopIntegration.maxArtworkBytes) {
          return
        }
        guard let data = data,
              !data.isEmpty,
              data.count <= DesktopIntegration.maxArtworkBytes else {
          return
        }
        self?.finishArtworkLoad(data: data, uri: uri, generation: generation)
      }
      artworkTask = task
      task.resume()

    case .file(let url):
      artworkQueue.async { [weak self] in
        guard let self = self else { return }
        guard let data = self.loadLocalArtworkData(url: url) else { return }
        self.finishArtworkLoad(data: data, uri: uri, generation: generation)
      }
    }
  }

  private func artworkURLSession() -> URLSession {
    if let session = artworkSession {
      return session
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = DesktopIntegration.artworkTimeout
    configuration.timeoutIntervalForResource = DesktopIntegration.artworkTimeout
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    let session = URLSession(configuration: configuration)
    artworkSession = session
    return session
  }

  private func loadLocalArtworkData(url: URL) -> Data? {
    guard url.isFileURL else { return nil }
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          values.isRegularFile == true,
          let fileSize = values.fileSize,
          fileSize > 0,
          fileSize <= DesktopIntegration.maxArtworkBytes else {
      return nil
    }
    guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
          !data.isEmpty,
          data.count <= DesktopIntegration.maxArtworkBytes else {
      return nil
    }
    return data
  }

  private func finishArtworkLoad(data: Data, uri: String, generation: Int) {
    onMain { [weak self] in
      guard let self = self, !self.isShutdown else { return }
      guard generation == self.artworkGeneration, self.currentArtworkUri == uri else { return }
      guard let image = NSImage(data: data),
            image.isValid,
            image.size.width > 0,
            image.size.height > 0 else {
        return
      }
      let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in
        return image
      }
      self.storeArtworkInCache(artwork, for: uri)
      self.currentArtwork = artwork
      if let snapshot = self.currentSnapshot {
        self.applyNowPlayingInfo(snapshot)
      }
    }
  }

  private func cachedArtwork(for uri: String) -> MPMediaItemArtwork? {
    guard let artwork = artworkCache[uri] else { return nil }
    if let index = artworkCacheOrder.firstIndex(of: uri) {
      artworkCacheOrder.remove(at: index)
    }
    artworkCacheOrder.append(uri)
    return artwork
  }

  private func storeArtworkInCache(_ artwork: MPMediaItemArtwork, for uri: String) {
    artworkCache[uri] = artwork
    if let index = artworkCacheOrder.firstIndex(of: uri) {
      artworkCacheOrder.remove(at: index)
    }
    artworkCacheOrder.append(uri)
    while artworkCacheOrder.count > DesktopIntegration.maxArtworkCacheCount {
      let evicted = artworkCacheOrder.removeFirst()
      artworkCache.removeValue(forKey: evicted)
    }
  }

  // MARK: - Shutdown

  private func shutdownOnMain() {
    guard !isShutdown else { return }
    isShutdown = true
    artworkGeneration &+= 1
    artworkTask?.cancel()
    artworkTask = nil
    artworkSession?.invalidateAndCancel()
    artworkSession = nil
    currentTrackId = nil
    currentArtworkUri = nil
    currentArtwork = nil
    artworkRequested = false
    currentSnapshot = nil
    artworkCache.removeAll()
    artworkCacheOrder.removeAll()
    nowPlayingInfoCenter.nowPlayingInfo = nil
    nowPlayingInfoCenter.playbackState = .stopped
    unbindRemoteCommands()
    disableAllMediaCommands()
    eventSink = nil
    methodChannel.setMethodCallHandler(nil)
    eventChannel.setStreamHandler(nil)
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
    trayMenu = nil
  }
}

private struct MediaSnapshot {
  let id: String
  let title: String
  let artist: String
  let album: String
  let durationMs: Int64
  let artworkUri: String?
  let positionMs: Int64
  let playing: Bool
  let loading: Bool
  let buffering: Bool
  let canNext: Bool
  let canPrevious: Bool
  let intentEpoch: Int64

  init(map: [String: Any]) {
    let rawArtworkUri = map["artworkUri"] as? String
    let parsedArtworkUri: String?
    if let rawArtworkUri = rawArtworkUri, !rawArtworkUri.isEmpty {
      parsedArtworkUri = rawArtworkUri
    } else {
      parsedArtworkUri = nil
    }
    self.id = map["id"] as? String ?? ""
    self.title = map["title"] as? String ?? ""
    self.artist = map["artist"] as? String ?? ""
    self.album = map["album"] as? String ?? ""
    self.durationMs = max(0, MediaSnapshot.int64Value(map["durationMs"]))
    self.artworkUri = parsedArtworkUri
    self.positionMs = max(0, MediaSnapshot.int64Value(map["positionMs"]))
    self.playing = MediaSnapshot.boolValue(map["playing"])
    self.loading = MediaSnapshot.boolValue(map["loading"])
    self.buffering = MediaSnapshot.boolValue(map["buffering"])
    self.canNext = MediaSnapshot.boolValue(map["canNext"])
    self.canPrevious = MediaSnapshot.boolValue(map["canPrevious"])
    self.intentEpoch = MediaSnapshot.int64Value(map["intentEpoch"])
  }

  private static func int64Value(_ value: Any?) -> Int64 {
    if let number = value as? NSNumber {
      return number.int64Value
    }
    if let intValue = value as? Int {
      return Int64(intValue)
    }
    if let doubleValue = value as? Double {
      return Int64(doubleValue)
    }
    return 0
  }

  private static func boolValue(_ value: Any?) -> Bool {
    if let boolValue = value as? Bool {
      return boolValue
    }
    if let number = value as? NSNumber {
      return number.boolValue
    }
    return false
  }
}
