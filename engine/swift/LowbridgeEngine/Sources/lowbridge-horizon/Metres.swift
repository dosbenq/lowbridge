// Kept out of main.swift: on Linux (swift 6.0) a nested function in another file capturing a main.swift function crashes the compiler.
import Foundation

func metres(_ p: (lat: Double, lon: Double), _ q: (lat: Double, lon: Double)) -> Double {
    let c = cos(p.lat * .pi / 180), dx = (p.lon - q.lon) * 111_320 * c, dy = (p.lat - q.lat) * 110_574
    return (dx * dx + dy * dy).squareRoot()
}
