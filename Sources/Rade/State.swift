// SPDX-License-Identifier: GPL-3.0-only
import CRade

extension rd_state_t {
    var lights: [UInt8] { withUnsafeBytes(of: light) { Array($0) } }
}
