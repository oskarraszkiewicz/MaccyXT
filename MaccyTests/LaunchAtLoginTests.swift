import Defaults
import ServiceManagement
import XCTest
@testable import Maccy

final class LaunchAtLoginTests: XCTestCase {
  override func setUp() {
    super.setUp()
    Defaults.reset(.launchAtLogin)
  }

  override func tearDown() {
    Defaults.reset(.launchAtLogin)
    super.tearDown()
  }

  func testLaunchAtLoginIsEnabledByDefault() {
    XCTAssertTrue(Defaults[.launchAtLogin])
  }

  func testLoginItemCountsAsRegisteredWhileApprovalIsPending() {
    XCTAssertTrue(LaunchAtLogin.isRegistered(status: .enabled))
    XCTAssertTrue(LaunchAtLogin.isRegistered(status: .requiresApproval))
    XCTAssertFalse(LaunchAtLogin.isRegistered(status: .notRegistered))
    XCTAssertFalse(LaunchAtLogin.isRegistered(status: .notFound))
  }

  func testLoginItemIsOnlyRegisteredWhenItIsMissing() {
    XCTAssertTrue(LaunchAtLogin.shouldRegister(desired: true, status: .notRegistered))
    XCTAssertTrue(LaunchAtLogin.shouldRegister(desired: true, status: .notFound))
    XCTAssertFalse(LaunchAtLogin.shouldRegister(desired: true, status: .enabled))
    XCTAssertFalse(LaunchAtLogin.shouldRegister(desired: true, status: .requiresApproval))
    XCTAssertFalse(LaunchAtLogin.shouldRegister(desired: false, status: .notRegistered))
    XCTAssertFalse(LaunchAtLogin.shouldRegister(desired: false, status: .enabled))
  }

  func testSharedMutationDecisionMatchesLoginItemStatus() {
    XCTAssertEqual(LoginItemSupport.mutation(desired: true, status: .notFound), .register)
    XCTAssertEqual(LoginItemSupport.mutation(desired: false, status: .enabled), .unregister)
    XCTAssertEqual(LoginItemSupport.mutation(desired: true, status: .requiresApproval), nil)
    XCTAssertEqual(LoginItemSupport.mutation(desired: false, status: .notRegistered), nil)
  }

  func testDisabledPreferenceNeverRegistersTheLoginItem() {
    Defaults[.launchAtLogin] = false
    XCTAssertNil(LaunchAtLogin.registerIfNeeded())
  }
}
