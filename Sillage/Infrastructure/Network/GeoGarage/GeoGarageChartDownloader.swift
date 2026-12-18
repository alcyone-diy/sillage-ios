//
//  GeoGarageChartDownloader.swift
//  Alcyone Sillage
//
//  Created by Alcyone on 2026-08-16.
//  Copyright © 2026 Alcyone.
//  This file is released under the MIT License.
//  See LICENSE file in the project root for full license information.
//

import Foundation
import os
import OSLog

/// A thread-safe, persistent service responsible for downloading generated MBTiles archives via
/// iOS native background `URLSession` (`URLSessionDownloadTask`), performing chunk-based streaming MD5
/// validation, guaranteed temporary file cleanup, remote CAAS server cleanup, and local filesystem persistence.
final class GeoGarageChartDownloader: NSObject, GeoGarageChartDownloaderProtocol, @unchecked Sendable {

  static let backgroundSessionIdentifier = "com.alcyone.sillage.geogaragedownloads"

  private struct ActiveTaskContext {
    let progressHandler: (@Sendable (Int64, Int64) -> Void)?
    var continuation: CheckedContinuation<URL, Error>?
  }

  private let packageService: GeoGaragePackageServiceProtocol
  private let downloadRepository: GeoGarageDownloadRepositoryProtocol
  private let chartsDirectoryURL: URL?
  private let delegateRelay: SessionDelegateRelay
  private let session: URLSession

  private let tasksLock = OSAllocatedUnfairLock<[Int: ActiveTaskContext]>(initialState: [:])
  private let activePackageIDsLock = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
  private let backgroundCompletionHandlerLock = OSAllocatedUnfairLock<(@MainActor () -> Void)?>(initialState: nil)

  private var stagingDirectoryURL: URL {
    let baseDir = chartsDirectoryURL
      ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return baseDir.appendingPathComponent("GeoGarageStaging", isDirectory: true)
  }

  private func stagingFileURL(for packageID: UUID) -> URL {
    stagingDirectoryURL.appendingPathComponent("\(packageID.uuidString.lowercased()).mbtiles")
  }

  init(
    packageService: GeoGaragePackageServiceProtocol,
    downloadRepository: GeoGarageDownloadRepositoryProtocol,
    sessionConfiguration: URLSessionConfiguration? = nil,
    chartsDirectoryURL: URL? = nil,
    initialBackgroundCompletionHandler: (@MainActor () -> Void)? = nil
  ) {
    self.packageService = packageService
    self.downloadRepository = downloadRepository
    self.chartsDirectoryURL = chartsDirectoryURL

    // Register any pending system completion handler BEFORE creating the background URLSession
    // so an immediate `nsurlsessiond` event replay cannot fire `urlSessionDidFinishEvents` ahead of it.
    if let initialBackgroundCompletionHandler {
      self.backgroundCompletionHandlerLock.withLock {
        $0 = initialBackgroundCompletionHandler
      }
    }

    let config: URLSessionConfiguration
    if let sessionConfiguration {
      config = sessionConfiguration
    } else {
      config = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
      config.isDiscretionary = false
      config.sessionSendsLaunchEvents = true
      config.waitsForConnectivity = true
    }

    let queue = OperationQueue()
    queue.name = "com.alcyone.sillage.geogaragedownloader.queue"
    queue.maxConcurrentOperationCount = 2
    // Hold delegate delivery until `super.init()` completes and `relay` points to `self`.
    queue.isSuspended = true

    let relay = SessionDelegateRelay()
    self.delegateRelay = relay
    self.session = URLSession(configuration: config, delegate: relay, delegateQueue: queue)

    super.init()

    relay.setOwner(self)
    queue.isSuspended = false
  }

  // MARK: - Background URLSession Completion Handling

  func setBackgroundCompletionHandler(_ handler: @escaping @MainActor () -> Void) {
    backgroundCompletionHandlerLock.withLock {
      $0 = handler
    }
  }

  // MARK: - Orphan Cleanup

  // Why `@concurrent`: `SWIFT_APPROACHABLE_CONCURRENCY = YES` would otherwise run staging
  // directory scans and file deletions on the caller's `@MainActor`.
  @concurrent
  func cleanupOrphanedDownloads(retainingPackageIDs: Set<UUID>) async {
    let retainedLowercased = Set(retainingPackageIDs.map { $0.uuidString.lowercased() })
    let isProtectedPackage: (String) -> Bool = { [activePackageIDsLock] normalizedID in
      if retainedLowercased.contains(normalizedID) { return true }
      return activePackageIDsLock.withLock { $0[normalizedID] != nil }
    }

    let existingTasks = await session.allTasks
    for task in existingTasks {
      let hasActiveContinuation = tasksLock.withLock { $0[task.taskIdentifier] != nil }
      guard !hasActiveContinuation else { continue }

      if let desc = task.taskDescription?.lowercased(), isProtectedPackage(desc) {
        continue
      }
      Logger.caas.info("Cancelling orphaned background download task \(task.taskIdentifier, privacy: .public)")
      task.cancel()
    }

    let stagingDir = stagingDirectoryURL
    guard FileManager.default.fileExists(atPath: stagingDir.path),
          let contents = try? FileManager.default.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil) else {
      return
    }

    for fileURL in contents {
      let stem = fileURL.deletingPathExtension().lastPathComponent.lowercased()
      if !isProtectedPackage(stem) {
        try? FileManager.default.removeItem(at: fileURL)
        Logger.caas.info("Removed orphaned staged file at \(fileURL.path, privacy: .public)")
      }
    }
  }

  // MARK: - Download Pipeline

  @concurrent
  func download(
    packageID: UUID,
    downloadURL: URL,
    expectedMD5: String,
    layerID: String,
    layerName: String,
    boundsWKT: String,
    zoomMax: Int? = nil,
    accessToken: String,
    localID: UUID? = nil,
    progressHandler: (@Sendable (Int64, Int64) -> Void)? = nil
  ) async throws(CaasError) -> OfflineChartDownload {
    let appliedZoomMax = zoomMax ?? AppConstants.Cartography.Zoom.defaultOfflineZoomMax
    let expectedStagingURL = stagingFileURL(for: packageID)
    let normalizedPackageID = packageID.uuidString.lowercased()
    activePackageIDsLock.withLock { $0[normalizedPackageID, default: 0] += 1 }
    defer {
      activePackageIDsLock.withLock { counts in
        if let current = counts[normalizedPackageID], current > 1 {
          counts[normalizedPackageID] = current - 1
        } else {
          counts.removeValue(forKey: normalizedPackageID)
        }
      }
    }

    let stagedTempLocation: URL
    if FileManager.default.fileExists(atPath: expectedStagingURL.path) {
      Logger.caas.info("Found already-completed background download in staging for package \(packageID.uuidString, privacy: .public)")
      stagedTempLocation = expectedStagingURL
    } else {
      Logger.caas.info("Initiating or reattaching background download for package \(packageID.uuidString, privacy: .public) from \(downloadURL.absoluteString, privacy: .public)")

      let existingTasks = await session.allTasks
      let matchingTask = existingTasks.compactMap { $0 as? URLSessionDownloadTask }.first { task in
        guard task.state != .canceling && task.state != .completed else { return false }
        if let desc = task.taskDescription, desc.caseInsensitiveCompare(packageID.uuidString) == .orderedSame {
          return true
        }
        return task.originalRequest?.url == downloadURL
      }

      if FileManager.default.fileExists(atPath: expectedStagingURL.path) {
        Logger.caas.info("Found staged file after task inspection for package \(packageID.uuidString, privacy: .public)")
        stagedTempLocation = expectedStagingURL
      } else {
        let downloadTask: URLSessionDownloadTask
        if let matchingTask {
          Logger.caas.info("Reattaching to active background download task \(matchingTask.taskIdentifier, privacy: .public) for package \(packageID.uuidString, privacy: .public)")
          matchingTask.taskDescription = packageID.uuidString
          downloadTask = matchingTask
        } else {
          let newTask = session.downloadTask(with: downloadURL)
          newTask.taskDescription = packageID.uuidString
          downloadTask = newTask
        }

        let taskID = downloadTask.taskIdentifier

        do {
          stagedTempLocation = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
              let alreadyStaged = tasksLock.withLock { state -> Bool in
                if FileManager.default.fileExists(atPath: expectedStagingURL.path) {
                  return true
                }
                state[taskID] = ActiveTaskContext(
                  progressHandler: progressHandler,
                  continuation: continuation
                )
                return false
              }
              if alreadyStaged {
                continuation.resume(returning: expectedStagingURL)
              } else {
                downloadTask.resume()
              }
            }
          } onCancel: {
            downloadTask.cancel()
          }
        } catch let error as CaasError {
          tasksLock.withLock { _ = $0.removeValue(forKey: taskID) }
          Logger.caas.error("Download failed for package \(packageID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
          throw error
        } catch {
          tasksLock.withLock { _ = $0.removeValue(forKey: taskID) }
          Logger.caas.error("Download failed for package \(packageID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
          throw CaasError.fromTransportError(error) { .downloadFailed(underlying: $0) }
        }
      }
    }

    // Guaranteed cleanup of the staged file
    defer {
      if FileManager.default.fileExists(atPath: stagedTempLocation.path) {
        try? FileManager.default.removeItem(at: stagedTempLocation)
        Logger.caas.debug("Cleaned up staged temporary download file at \(stagedTempLocation.path, privacy: .public)")
      }
    }

    // 1. Streamed MD5 Validation (1 MB chunks with cooperative Task.yield - zero OOM / UI freeze risk)
    Logger.caas.debug("Validating MD5 checksum in streaming mode for package \(packageID.uuidString, privacy: .public)")
    try await StreamingMD5Validator.validateMD5(for: stagedTempLocation, expectedMD5: expectedMD5)
    Logger.caas.info("MD5 checksum successfully verified for package \(packageID.uuidString, privacy: .public)")

    // 2. Prepare Destination in Library/Application Support/GeoGarage/ (excluded from iCloud backup)
    let destinationDirectory: URL
    if let customDir = chartsDirectoryURL {
      do {
        destinationDirectory = try ChartStorageLocations.prepareProtectedExcludedDirectory(at: customDir)
      } catch {
        throw CaasError.fileSystemError(underlying: "Unable to create GeoGarage directory: \(error.localizedDescription)")
      }
    } else if let appSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      do {
        destinationDirectory = try ChartStorageLocations.prepareGeoGarageDirectory(in: appSupportURL)
      } catch {
        throw CaasError.fileSystemError(underlying: "Unable to create GeoGarage directory: \(error.localizedDescription)")
      }
    } else {
      throw CaasError.fileSystemError(underlying: "Application Support directory is inaccessible.")
    }

    let recordID = localID ?? packageID
    let fileName = "\(layerID)_\(recordID.uuidString.lowercased()).mbtiles"
    let destinationFileURL = destinationDirectory.appendingPathComponent(fileName)
    let relativePath = "\(ChartStorageLocations.geoGarageFolderName)/\(fileName)"

    // Remove existing file at destination if present (e.g. retry)
    if FileManager.default.fileExists(atPath: destinationFileURL.path) {
      try? FileManager.default.removeItem(at: destinationFileURL)
    }

    do {
      try FileManager.default.moveItem(at: stagedTempLocation, to: destinationFileURL)
      Logger.caas.info("Relocated downloaded package to \(destinationFileURL.path, privacy: .public)")
    } catch {
      throw CaasError.fileSystemError(underlying: "Failed to move downloaded file to destination: \(error.localizedDescription)")
    }

    // 3. Register download record in repository before deleting the remote package so a DB failure
    // or mid-network interruption cannot destroy the CAAS copy or leave an orphaned local MBTiles.
    let fileSize: Measurement<UnitInformationStorage>?
    if let attrs = try? FileManager.default.attributesOfItem(atPath: destinationFileURL.path),
       let bytes = attrs[.size] as? Int64 {
      fileSize = Measurement(value: Double(bytes), unit: .bytes)
    } else {
      fileSize = nil
    }

    let record = OfflineChartDownload(
      id: recordID,
      layerID: layerID,
      layerName: layerName,
      downloadDate: Date(),
      relativePath: relativePath,
      md5: expectedMD5.lowercased(),
      zoomMax: appliedZoomMax,
      boundsWKT: boundsWKT,
      fileSize: fileSize
    )

    do {
      try await downloadRepository.save(record)
      Logger.caas.info("Successfully registered download record for package \(packageID.uuidString, privacy: .public)")
    } catch {
      Logger.caas.error("Failed to persist download record for package \(packageID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
      // Roll back the moved archive so a failed DB commit does not leak an unreferenced file on disk.
      if FileManager.default.fileExists(atPath: destinationFileURL.path) {
        do {
          try FileManager.default.removeItem(at: destinationFileURL)
          Logger.caas.debug("Rolled back orphaned MBTiles file at \(destinationFileURL.path, privacy: .public)")
        } catch {
          Logger.caas.warning("Failed to roll back orphaned MBTiles file at \(destinationFileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }
      throw CaasError.fileSystemError(underlying: "Failed to persist download repository: \(error.localizedDescription)")
    }

    // 4. Delete remote package from CAAS server to free server storage (non-fatal, after local commit)
    do {
      try await packageService.deletePackage(packageID: packageID, accessToken: accessToken)
      Logger.caas.info("Deleted remote package \(packageID.uuidString, privacy: .public) on CAAS server.")
    } catch {
      Logger.caas.warning("Failed to delete remote package on CAAS server (non-fatal): \(error.localizedDescription, privacy: .public)")
    }

    return record
  }

  // MARK: - Delete Local Chart

  @concurrent
  func deleteLocalChart(id: UUID) async throws(CaasError) {
    let targetRecord = await MainActor.run {
      downloadRepository.downloads.first(where: { $0.id == id })
    }
    guard let record = targetRecord else {
      return
    }

    if let fileURL = record.resolvedFileURL(), FileManager.default.fileExists(atPath: fileURL.path) {
      do {
        try FileManager.default.removeItem(at: fileURL)
        Logger.caas.info("Deleted local MBTiles file at \(fileURL.path, privacy: .public)")
      } catch {
        throw CaasError.fileSystemError(underlying: "Failed to delete local MBTiles file: \(error.localizedDescription)")
      }
    }

    do {
      try await downloadRepository.delete(id: id)
    } catch {
      throw CaasError.fileSystemError(underlying: "Failed to update download repository after deleting file: \(error.localizedDescription)")
    }
  }

  // MARK: - URLSessionDownloadDelegate

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    let taskID = downloadTask.taskIdentifier
    let handler = tasksLock.withLock { $0[taskID]?.progressHandler }
    handler?(totalBytesWritten, totalBytesExpectedToWrite)
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    let taskID = downloadTask.taskIdentifier

    guard let rawDescription = downloadTask.taskDescription,
          let packageID = UUID(uuidString: rawDescription) else {
      let continuation = tasksLock.withLock { $0.removeValue(forKey: taskID)?.continuation }
      try? FileManager.default.removeItem(at: location)
      continuation?.resume(throwing: CaasError.downloadFailed(underlying: "Missing or invalid packageID taskDescription on background download task."))
      return
    }

    guard let httpResponse = downloadTask.response as? HTTPURLResponse else {
      let continuation = tasksLock.withLock { $0.removeValue(forKey: taskID)?.continuation }
      try? FileManager.default.removeItem(at: location)
      Logger.caas.error("Background download failed for package \(packageID.uuidString, privacy: .public): missing HTTPURLResponse")
      continuation?.resume(throwing: CaasError.downloadFailed(underlying: "Invalid non-HTTP response received."))
      return
    }

    guard (200...299).contains(httpResponse.statusCode) else {
      let continuation = tasksLock.withLock { $0.removeValue(forKey: taskID)?.continuation }
      try? FileManager.default.removeItem(at: location)
      Logger.caas.error("Background download failed for package \(packageID.uuidString, privacy: .public) with HTTP \(httpResponse.statusCode, privacy: .public)")
      let caasError: CaasError = (httpResponse.statusCode == 401 || httpResponse.statusCode == 403)
        ? .authenticationRequired
        : .requestFailed(statusCode: httpResponse.statusCode)
      continuation?.resume(throwing: caasError)
      return
    }

    // Apple requirement: The file at `location` will be deleted immediately after this method returns.
    // Move it synchronously to a deterministic path in GeoGarageStaging/<packageID>.mbtiles so it survives
    // even if `didFinishDownloadingTo` fires before `resumePendingDownloadIfNeeded()` registers a continuation.
    let stagingDir = stagingDirectoryURL
    let stagedURL = stagingFileURL(for: packageID)
    do {
      if !FileManager.default.fileExists(atPath: stagingDir.path) {
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
      }
      if FileManager.default.fileExists(atPath: stagedURL.path) {
        try FileManager.default.removeItem(at: stagedURL)
      }
      try FileManager.default.moveItem(at: location, to: stagedURL)

      let continuation = tasksLock.withLock { $0.removeValue(forKey: taskID)?.continuation }
      continuation?.resume(returning: stagedURL)
    } catch {
      let continuation = tasksLock.withLock { $0.removeValue(forKey: taskID)?.continuation }
      continuation?.resume(throwing: error)
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    guard let error else { return }
    let taskID = task.taskIdentifier
    let continuation = tasksLock.withLock { $0.removeValue(forKey: taskID)?.continuation }
    continuation?.resume(throwing: error)
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    Logger.caas.info("All background URLSession events finished for session \(session.configuration.identifier ?? "default", privacy: .public)")
    let handler = backgroundCompletionHandlerLock.withLock {
      let current = $0
      $0 = nil
      return current
    }
    if let handler {
      Task { @MainActor in
        Logger.caas.info("Invoking background URLSession completion handler on MainActor")
        handler()
      }
    }
  }
}

/// Forwards `URLSessionDownloadDelegate` events to `GeoGarageChartDownloader` weakly so `session`
/// can be initialized as a non-optional `let` before `super.init()` without forced unwrapping (`!`)
/// and without creating a strong retain cycle between `URLSession` and `GeoGarageChartDownloader`.
private final class SessionDelegateRelay: NSObject, URLSessionDownloadDelegate, Sendable {
  private struct WeakOwner {
    weak var value: GeoGarageChartDownloader?
  }

  private let ownerLock = OSAllocatedUnfairLock<WeakOwner>(initialState: WeakOwner(value: nil))

  func setOwner(_ owner: GeoGarageChartDownloader) {
    ownerLock.withLock {
      $0.value = owner
    }
  }

  private var owner: GeoGarageChartDownloader? {
    ownerLock.withLock { $0.value }
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    owner?.urlSession(
      session,
      downloadTask: downloadTask,
      didWriteData: bytesWritten,
      totalBytesWritten: totalBytesWritten,
      totalBytesExpectedToWrite: totalBytesExpectedToWrite
    )
  }

  func urlSession(
    _ session: URLSession,
    downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    owner?.urlSession(session, downloadTask: downloadTask, didFinishDownloadingTo: location)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    owner?.urlSession(session, task: task, didCompleteWithError: error)
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    owner?.urlSessionDidFinishEvents(forBackgroundURLSession: session)
  }
}
