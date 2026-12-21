import Foundation

// Each test file defines one `registerXxxTests()` function.
registerProcessControllerTests()
registerPortScannerTests()
registerProjectDetectorTests()
registerDockerClientTests()
registerConfigStoreTests()
exit(await runAllTests())
