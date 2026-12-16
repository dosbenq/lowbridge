import MapLibre
import Metal
import simd

/// LB-074 spike: a few hand-picked landmark models (GLB files in MapAssets/landmarks, built by
/// scripts/lb074/make_landmarks.py) drawn by a Metal custom style layer over the map.
/// Off unless the `landmarks` default is true (launch with `-landmarks YES`), so normal app behaviour is unchanged.
enum Landmarks {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "landmarks") }
    static let layerID = "lb074_landmarks"
    /// `-landmarkStage lane` pins the stage (screenshots); otherwise it follows guidance.
    static let pinnedStage = Stage(rawValue: UserDefaults.standard.string(forKey: "landmarkStage") ?? "")

    /// Overview and Cruise show the models; the lane stage hides them so memory and attention go to the lanes.
    enum Stage: String { case overview, cruise, lane }

    struct Model {
        var id: String, name: String
        var anchor: CLLocationCoordinate2D
        var vertices: [Vertex]  // east, north, up metres from the anchor
        var indices: [UInt32]
    }

    struct Vertex {
        var position: SIMD3<Float>, normal: SIMD3<Float>, color: SIMD4<Float>
    }

    struct Entry: Decodable { var id: String, name: String, lat: Double, lon: Double, file: String }

    static var folder: URL { Bundle.main.bundleURL.appending(path: "MapAssets/landmarks") }

    /// Every model in the manifest; a file that fails to parse is skipped (and logged).
    static func load() -> [Model] {
        guard let data = try? Data(contentsOf: folder.appending(path: "landmarks.json")),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.compactMap { e in
            do {
                let (v, i) = try GLB.mesh(Data(contentsOf: folder.appending(path: e.file)))
                return Model(id: e.id, name: e.name, anchor: .init(latitude: e.lat, longitude: e.lon), vertices: v, indices: i)
            } catch {
                print("LANDMARK \(e.id) failed: \(error)")
                return nil
            }
        }
    }
}

/// The small glTF 2.0 binary subset the generator writes: one mesh, triangle primitives with POSITION, NORMAL and
/// COLOR_0 (float VEC3 or VEC4), uint16 or uint32 indices. glTF is Y up with -Z north; the layer wants east, north, up.
enum GLB {
    struct Failure: Error { var what: String }

    static func mesh(_ d: Data) throws -> ([Landmarks.Vertex], [UInt32]) {
        func u32(_ o: Int) -> Int { Int(d[o..<o + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
        guard d.count >= 20, u32(0) == 0x4654_6C67 else { throw Failure(what: "not a GLB") }
        let jsonLen = u32(12)
        guard u32(16) == 0x4E4F_534A, d.count >= 28 + jsonLen else { throw Failure(what: "no JSON chunk") }
        let json = try JSONSerialization.jsonObject(with: d[20..<20 + jsonLen]) as! [String: Any]
        let binStart = 20 + jsonLen + 8
        guard d.count >= binStart, u32(20 + jsonLen + 4) == 0x004E_4942 else { throw Failure(what: "no BIN chunk") }
        let accessors = json["accessors"] as? [[String: Any]] ?? [], views = json["bufferViews"] as? [[String: Any]] ?? []

        func floats(_ a: Int) throws -> (count: Int, comps: Int, values: [Float]) {
            let acc = accessors[a], view = views[acc["bufferView"] as! Int]
            guard acc["componentType"] as? Int == 5126 else { throw Failure(what: "accessor \(a) not float") }
            let comps = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4][acc["type"] as! String]!
            let count = acc["count"] as! Int
            let off = binStart + (view["byteOffset"] as? Int ?? 0) + (acc["byteOffset"] as? Int ?? 0)
            let vals = d[off..<off + count * comps * 4].withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return (count, comps, vals)
        }
        func ints(_ a: Int) throws -> [UInt32] {
            let acc = accessors[a], view = views[acc["bufferView"] as! Int], count = acc["count"] as! Int
            let off = binStart + (view["byteOffset"] as? Int ?? 0) + (acc["byteOffset"] as? Int ?? 0)
            switch acc["componentType"] as? Int {
            case 5123: return d[off..<off + count * 2].withUnsafeBytes { $0.bindMemory(to: UInt16.self).map(UInt32.init) }
            case 5125: return d[off..<off + count * 4].withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            default: throw Failure(what: "indices type")
            }
        }

        var verts: [Landmarks.Vertex] = [], idx: [UInt32] = []
        for mesh in json["meshes"] as? [[String: Any]] ?? [] {
            for prim in mesh["primitives"] as? [[String: Any]] ?? [] {
                let attr = prim["attributes"] as! [String: Int]
                guard let pa = attr["POSITION"], let na = attr["NORMAL"], let ia = prim["indices"] as? Int else { throw Failure(what: "attributes") }
                let p = try floats(pa), n = try floats(na)
                let c = try attr["COLOR_0"].map(floats)
                let base = UInt32(verts.count)
                for i in 0..<p.count {
                    let P = p.values[i * 3..<i * 3 + 3].map { $0 }, N = n.values[i * 3..<i * 3 + 3].map { $0 }
                    var col = SIMD4<Float>(0.8, 0.8, 0.8, 1)
                    if let c { for k in 0..<c.comps { col[k] = c.values[i * c.comps + k] } }
                    verts.append(.init(position: [P[0], -P[2], P[1]], normal: [N[0], -N[2], N[1]], color: col))
                }
                idx += try ints(ia).map { $0 + base }
            }
        }
        guard !verts.isEmpty else { throw Failure(what: "empty mesh") }
        return (verts, idx)
    }
}

/// Draws the landmark models with Metal inside MapLibre's render pass, using the map's own projection matrix, so they
/// stay glued to the map through pan, zoom, pitch and rotation. Hidden in the lane stage (`stage = .lane`).
final class LandmarkLayer: MLNCustomStyleLayer {
    var stage = Landmarks.Stage.overview { didSet { if stage != oldValue { setNeedsDisplay() } } }
    var dark = false
    /// Models drawn in the last frame and in total (the bench checks that the lane stage draws none).
    private(set) var drawnLastFrame = 0, framesDrawn = 0

    /// Parsed off the main thread when the layer is created (reading and parsing the GLB files on the main thread
    /// was part of the first-second hitch); empty, so nothing draws, until it arrives.
    private var models: [Landmarks.Model] = []

    override init(identifier: String) {
        super.init(identifier: identifier)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = Landmarks.load()
            DispatchQueue.main.async {
                self?.models = loaded
                self?.setNeedsDisplay()
            }
        }
    }
    private var device: MTLDevice?, pipeline: MTLRenderPipelineState?, depth: MTLDepthStencilState?
    private var resetPipeline: MTLRenderPipelineState?, resetDepth: MTLDepthStencilState?
    private var formats: (MTLPixelFormat, MTLPixelFormat, MTLPixelFormat, Int)?
    private var buffers: [(v: MTLBuffer, i: MTLBuffer, count: Int)] = []

    var triangleCount: Int { models.reduce(0) { $0 + $1.indices.count / 3 } }
    var modelBytes: Int { models.reduce(0) { $0 + $1.vertices.count * MemoryLayout<Landmarks.Vertex>.stride + $1.indices.count * 4 } }

    struct Uniforms { var mvp: simd_float4x4, tint: SIMD4<Float>, light: SIMD4<Float> }

    override func draw(in mapView: MLNMapView, with ctx: MLNStyleLayerDrawingContext) {
        drawnLastFrame = 0
        guard stage != .lane, !models.isEmpty, let enc = renderEncoder, let pass = renderPassDesc,
              let color = pass.colorAttachments[0].texture else { return }
        let dev = enc.device
        let fmt = (color.pixelFormat, pass.depthAttachment.texture?.pixelFormat ?? .invalid,
                   pass.stencilAttachment.texture?.pixelFormat ?? .invalid, color.sampleCount)
        if device !== dev || formats.map({ $0 != fmt }) ?? true { setUp(dev, fmt) }
        guard let pipeline, buffers.count == models.count else { return }  // still building: draw nothing this frame

        let P = Self.matrix(ctx.projectionMatrix)
        let worldSize = 512 * pow(2, ctx.zoomLevel)
        // The flat map layers below have already written depth that would hide the models' lower parts (seen in the
        // simulator, worst looking straight down), so first reset depth to far with one full-screen triangle that
        // writes no colour; the models then only occlude each other. Layers above (route, labels) draw over them.
        if let resetPipeline, let resetDepth {
            enc.setRenderPipelineState(resetPipeline)
            enc.setDepthStencilState(resetDepth)
            enc.setCullMode(.none)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.setRenderPipelineState(pipeline)
        if let depth { enc.setDepthStencilState(depth) }
        enc.setCullMode(.back)  // the generator writes outward faces counter-clockwise
        enc.setFrontFacing(.counterClockwise)
        let tint: SIMD4<Float> = dark ? [0.62, 0.66, 0.78, 1] : [1, 1, 1, 1]
        let sun = simd_normalize(SIMD3<Float>(-0.45, -0.6, 0.66))  // towards the sun: south-west, high
        for (m, b) in zip(models, buffers) {
            let lat = m.anchor.latitude * .pi / 180
            let x = (m.anchor.longitude + 180) / 360 * worldSize
            let y = (1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2 * worldSize
            let ppm = worldSize / (2 * .pi * 6_378_137 * cos(lat))  // world pixels per metre at the anchor
            // Map z units are metres at the centre latitude; x/y are world pixels, y pointing south.
            var M = matrix_identity_double4x4
            M.columns.0 = [ppm, 0, 0, 0]; M.columns.1 = [0, -ppm, 0, 0]; M.columns.2 = [0, 0, 1, 0]; M.columns.3 = [x, y, 0, 1]
            var u = Uniforms(mvp: Self.float(P * M), tint: tint, light: SIMD4<Float>(sun, dark ? 0.55 : 0.45))
            enc.setVertexBuffer(b.v, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: b.count, indexType: .uint32, indexBuffer: b.i, indexBufferOffset: 0)
            drawnLastFrame += 1
        }
        framesDrawn += 1
    }

    /// Builds the library, pipelines, depth states and model buffers on a background queue (compiling the shader source and
    /// specialising the pipelines was a 191 ms stall on the iPhone's first draw),
    /// then hands them to the main thread. Until they arrive `draw` returns without drawing (LB-090).
    private func setUp(_ dev: MTLDevice, _ fmt: (MTLPixelFormat, MTLPixelFormat, MTLPixelFormat, Int)) {
        device = dev; formats = fmt
        pipeline = nil; resetPipeline = nil; depth = nil; resetDepth = nil; buffers = []
        let models = models, triangles = triangleCount, kb = modelBytes / 1024
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let built = Self.build(dev, fmt, models)
            DispatchQueue.main.async {
                guard let self, self.device === dev, self.formats.map({ $0 == fmt }) ?? false else { return }
                guard let built else { return }  // failed: formats stay set, so draw does not retry every frame
                (self.pipeline, self.resetPipeline, self.depth, self.resetDepth, self.buffers) = built
                print("LANDMARKS ready \(models.count) models, \(triangles) triangles, \(kb) KB, depth \(fmt.1 != .invalid)")
                self.setNeedsDisplay()
            }
        }
    }

    private typealias Built = (MTLRenderPipelineState, MTLRenderPipelineState?, MTLDepthStencilState?, MTLDepthStencilState?,
                               [(v: MTLBuffer, i: MTLBuffer, count: Int)])

    private static func build(_ dev: MTLDevice, _ fmt: (MTLPixelFormat, MTLPixelFormat, MTLPixelFormat, Int),
                              _ models: [Landmarks.Model]) -> Built? {
        do {
            let lib = try dev.makeLibrary(source: shader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "lb_landmark_v")
            d.fragmentFunction = lib.makeFunction(name: "lb_landmark_f")
            d.colorAttachments[0].pixelFormat = fmt.0
            d.depthAttachmentPixelFormat = fmt.1
            d.stencilAttachmentPixelFormat = fmt.2
            d.rasterSampleCount = fmt.3
            let vd = MTLVertexDescriptor()
            vd.attributes[0].format = .float3; vd.attributes[0].offset = 0
            vd.attributes[1].format = .float3; vd.attributes[1].offset = MemoryLayout<Landmarks.Vertex>.offset(of: \.normal)!
            vd.attributes[2].format = .float4; vd.attributes[2].offset = MemoryLayout<Landmarks.Vertex>.offset(of: \.color)!
            for a in 0..<3 { vd.attributes[a].bufferIndex = 0 }
            vd.layouts[0].stride = MemoryLayout<Landmarks.Vertex>.stride
            d.vertexDescriptor = vd
            let pipeline = try dev.makeRenderPipelineState(descriptor: d)
            var depth: MTLDepthStencilState?, resetDepth: MTLDepthStencilState?, resetPipeline: MTLRenderPipelineState?
            if fmt.1 != .invalid {
                let ds = MTLDepthStencilDescriptor()
                ds.depthCompareFunction = .lessEqual
                ds.isDepthWriteEnabled = true
                depth = dev.makeDepthStencilState(descriptor: ds)
                ds.depthCompareFunction = .always
                resetDepth = dev.makeDepthStencilState(descriptor: ds)
                let r = MTLRenderPipelineDescriptor()
                r.vertexFunction = lib.makeFunction(name: "lb_depth_reset_v")
                r.fragmentFunction = lib.makeFunction(name: "lb_depth_reset_f")
                r.colorAttachments[0].pixelFormat = fmt.0
                r.colorAttachments[0].writeMask = []
                r.depthAttachmentPixelFormat = fmt.1
                r.stencilAttachmentPixelFormat = fmt.2
                r.rasterSampleCount = fmt.3
                resetPipeline = try dev.makeRenderPipelineState(descriptor: r)
            }
            let buffers = try models.map { m -> (v: MTLBuffer, i: MTLBuffer, count: Int) in
                guard let v = dev.makeBuffer(bytes: m.vertices, length: m.vertices.count * MemoryLayout<Landmarks.Vertex>.stride),
                      let i = dev.makeBuffer(bytes: m.indices, length: m.indices.count * 4) else { throw GLB.Failure(what: "buffer") }
                return (v, i, m.indices.count)
            }
            return (pipeline, resetPipeline, depth, resetDepth, buffers)
        } catch {
            print("LANDMARKS setup failed: \(error)")
            return nil
        }
    }

    private static func float(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    private static func matrix(_ m: MLNMatrix4) -> simd_double4x4 {  // MapLibre's matrices are column-major
        simd_double4x4(columns: ([m.m00, m.m01, m.m02, m.m03], [m.m10, m.m11, m.m12, m.m13],
                                 [m.m20, m.m21, m.m22, m.m23], [m.m30, m.m31, m.m32, m.m33]))
    }
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct VIn { float3 pos [[attribute(0)]]; float3 nrm [[attribute(1)]]; float4 col [[attribute(2)]]; };
    struct U { float4x4 mvp; float4 tint; float4 light; };
    struct VOut { float4 position [[position]]; float4 color; };
    vertex VOut lb_landmark_v(VIn v [[stage_in]], constant U& u [[buffer(1)]]) {
        VOut o;
        float4 p = u.mvp * float4(v.pos, 1);
        p.z = (p.z + p.w) * 0.5;  // the map's matrix is GL style (z -1...1); Metal clips z to 0...1
        o.position = p;
        float diffuse = max(dot(normalize(v.nrm), u.light.xyz), 0.0);
        float shade = u.light.w + (1.0 - u.light.w) * diffuse;
        o.color = float4(v.col.rgb * u.tint.rgb * shade, 1);
        return o;
    }
    fragment float4 lb_landmark_f(VOut i [[stage_in]]) { return i.color; }
    vertex float4 lb_depth_reset_v(uint id [[vertex_id]]) {  // one triangle covering the screen, on the far plane
        float2 p = float2((id << 1) & 2, id & 2);
        return float4(p * 2.0 - 1.0, 1.0, 1.0);
    }
    fragment float4 lb_depth_reset_f() { return float4(0); }
    """
}
