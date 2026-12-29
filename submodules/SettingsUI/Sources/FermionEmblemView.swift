import MetalKit
import UIKit

enum FermionEmblemFinish: Int, CaseIterable {
    case blue, mint, violet, graphite

    func title(russian: Bool) -> String {
        switch self {
        case .blue: return russian ? "Синий" : "Blue"
        case .mint: return russian ? "Мятный" : "Mint"
        case .violet: return russian ? "Фиолетовый" : "Violet"
        case .graphite: return russian ? "Графитовый" : "Graphite"
        }
    }

    var fallbackColors: (Int, Int, Int) {
        switch self {
        case .blue: return (0x336493, 0x101C43, 0x9DEBFF)
        case .mint: return (0x32877A, 0x0B342F, 0xA6FFE9)
        case .violet: return (0x72549E, 0x291948, 0xE2C7FF)
        case .graphite: return (0x626671, 0x252731, 0xE6EBF0)
        }
    }
}

/// A small transparent Metal surface. No drawing or display link when the header is off screen.
final class FermionEmblemView: UIView, MTKViewDelegate {
    private let glow = CAGradientLayer()
    private var impulse: CFTimeInterval?
    private let fallback = UIImageView(image: FermionArtwork.icon(size: 88))
    private var surface: MTKView?
    private var renderer: FermionRenderer?
    private var phase: Double = 0
    private var previousTime: CFTimeInterval?
    var isInViewport = true {
        didSet { if oldValue != isInViewport { updatePlayback() } }
    }

    var animationEnabled = true {
        didSet { if oldValue != animationEnabled { updatePlayback() } }
    }

    var finish = FermionEmblemFinish.blue {
        didSet {
            guard oldValue != finish else { return }
            updateGlow()
            fallback.image = FermionArtwork.icon(size: 88, colors: finish.fallbackColors)
            if window != nil, isInViewport, surface?.isPaused == true { surface?.draw() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityLabel = "Fermion"
        accessibilityTraits = .button
        heightAnchor.constraint(equalToConstant: 136).isActive = true
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glow)
        updateGlow()
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(spin)))
        fallback.isHidden = true
        addSubview(fallback)
        for notification in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                             UIAccessibility.reduceMotionStatusDidChangeNotification,
                             Notification.Name.NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: notification, object: nil)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let renderer = FermionRenderer.shared
            DispatchQueue.main.async { [weak self] in
                if let renderer {
                    self?.install(renderer)
                } else {
                    self?.fallback.isHidden = false
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateGlow() {
        let color: UIColor
        switch finish {
        case .blue: color = .systemBlue
        case .mint: color = .systemTeal
        case .violet: color = .systemPurple
        case .graphite: color = .systemGray
        }
        let edge = finish == .blue ? UIColor.systemIndigo : color
        glow.colors = [color.withAlphaComponent(0.26).cgColor, edge.withAlphaComponent(0.10).cgColor, edge.withAlphaComponent(0).cgColor]
        glow.locations = [0, 0.48, 1]
    }

    override func accessibilityActivate() -> Bool {
        spin()
        return true
    }

    @objc private func spin() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard surface?.isPaused == false else { return }
        impulse = CACurrentMediaTime()
    }

    private func install(_ renderer: FermionRenderer) {
        let surface = MTKView(frame: .zero, device: renderer.queue.device)
        surface.isPaused = true
        surface.isOpaque = false
        surface.backgroundColor = .clear
        surface.autoResizeDrawable = false
        surface.delegate = self
        surface.preferredFramesPerSecond = 30
        surface.clearColor = MTLClearColorMake(0, 0, 0, 0)
        self.renderer = renderer
        self.surface = surface
        addSubview(surface)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glow.frame = CGRect(x: bounds.midX - 157, y: bounds.midY - 92, width: 314, height: 184)
        fallback.center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard let surface else { return }
        let edge = min(bounds.height, bounds.width)
        let pixels = edge * min(3, traitCollection.displayScale)
        let size = CGSize(width: pixels, height: pixels)
        surface.frame = CGRect(x: bounds.midX - edge / 2, y: bounds.midY - edge / 2, width: edge, height: edge)
        if surface.drawableSize != size {
            surface.drawableSize = size
            updatePlayback()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlayback()
    }

    @objc private func settingsChanged(_ notification: Notification) {
        if notification.name == UIApplication.willResignActiveNotification {
            surface?.isPaused = true
        } else {
            updatePlayback()
        }
    }

    private func updatePlayback() {
        previousTime = nil
        guard let surface else { return }
        let visible = window != nil && isInViewport && !surface.bounds.isEmpty && UIApplication.shared.applicationState == .active
        let still = !animationEnabled || UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled
        if visible && !still && surface.motionEffects.isEmpty {
            let tilt = UIInterpolatingMotionEffect(keyPath: "center.x", type: .tiltAlongHorizontalAxis)
            tilt.minimumRelativeValue = -7
            tilt.maximumRelativeValue = 7
            surface.addMotionEffect(tilt)
        } else if !visible || still {
            surface.motionEffects = []
            impulse = nil
        }
        surface.isPaused = !visible || still
        if visible && still { surface.draw() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let renderer, let descriptor = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = renderer.queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let now = CACurrentMediaTime()
        phase += min(0.08, now - (previousTime ?? now)) * (.pi / 4.0)
        previousTime = now
        var parameters = SIMD4<Float>(Float(phase.truncatingRemainder(dividingBy: 2 * .pi)),
            1.0 / Float(drawable.texture.width), Float(finish.rawValue), 0)
        if let impulse {
            let progress = min(1.0, Float(now - impulse) / 0.94)
            parameters.w = progress * progress * (3 - 2 * progress) * 2 * .pi
            if progress >= 1 { self.impulse = nil }
        }
        encoder.setRenderPipelineState(renderer.pipeline)
        encoder.setFragmentBytes(&parameters, length: MemoryLayout.size(ofValue: parameters), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

private final class FermionRenderer {
    static let shared = FermionRenderer()
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "vertexMain")
            descriptor.fragmentFunction = library.makeFunction(name: "fragmentMain")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            self.queue = queue
        } catch {
            #if DEBUG || targetEnvironment(simulator)
            print("Fermion emblem: \(error)")
            #endif
            return nil
        }
    }

    private static let shader = """
#include <metal_stdlib>
using namespace metal;

vertex float4 vertexMain(uint i [[vertex_id]]) {
    return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0, 1);
}

float2 rot(float2 p, float a) {
    return float2(p.x*cos(a) - p.y*sin(a), p.x*sin(a) + p.y*cos(a));
}

float line(float2 p, float2 a, float2 b) {
    float2 v = normalize(b - a);
    return dot(p - a, float2(-v.y, v.x));
}

// Smooth intersections avoid razor-sharp corners as the silhouette rotates.
float joinEdges(float a, float b, float radius) {
    float h = max(0.0, radius - abs(a-b));
    return max(a,b) + (0.25/radius) * h*h;
}

// Clockwise planar facets of the folded jet, with radiused edges.
float triangle(float2 p, float2 a, float2 b, float2 c) {
    return joinEdges(line(p,a,b), joinEdges(line(p,b,c), line(p,c,a),0.11),0.11);
}

float bevel(float edge, float z, float radius) {
    float2 d = float2(edge,z) + radius;
    return min(max(d.x,d.y), 0.0) + length(max(d,0.0)) - radius;
}

float2 scene(float3 p, float3 satellite) {
    const float2 a(-0.88, 0.02), b(0.67,0.61), c(0.32,-0.73), d(-0.40,-0.16);
    float2 q = p.xy;
    float fold = line(q,d,b);
    float wing = joinEdges(line(q,a,b),line(q,b,c),0.18);
    float side = joinEdges(wing, min(line(q,c,d),line(q,d,a)),0.15);
    float h = 0.085 + 0.11 * (1.-dot(q,q)) - 0.20 * abs(fold);
    float body = bevel(side, max(p.z - h, -p.z - 0.105), 0.068);
    float tail = bevel(triangle(q, d, float2(0.37,0.32), float2(-0.30,-0.76)), abs(p.z+0.078)-0.055, 0.038);
    float2 hit = body < tail ? float2(body,1) : float2(tail,2);
    float3 ring = p - float3(0.56,0.54,-0.145);
    float torus = length(float2(length(ring.xy)-0.304, ring.z))-0.019;
    if (torus < hit.x) hit = float2(torus,3);
    float ball = length(p-satellite) - 0.084;
    if (ball < hit.x) hit = float2(ball,4);
    return hit;
}

float3 shade(float3 p, float3 n, float3 ray, float id) {
    float3 r = reflect(ray,n);
    float fresnel = pow(1.0-saturate(dot(n,-ray)), 2.4);
    float l = saturate(dot(n,normalize(float3(-0.45,0.8,0.62))));
    float3 deep = mix(float3(0.035,0.23,0.93),float3(0.48,0.21,0.98),smoothstep(0.08,0.85,p.x-p.y));
    float3 ice = float3(0.13,0.84,1.);
    float3 tint = mix(deep,ice,smoothstep(-0.65,0.85,p.y-0.42*p.x));
    float3 col = tint * (0.57+0.55*l);
    if (id == 2) col = float3(0.045,0.19,0.59) * (0.5+0.72*l);
    if (id >= 3) col = mix(float3(0.02,0.29,0.8),float3(0.48,0.95,1.),l);
    // Studio strips across the rolled edges, plus a cool rim from below.
    float soft = smoothstep(0.14,0.96, r.y-r.x*0.42);
    float spec = pow(saturate(dot(r,normalize(float3(-0.76,0.28,0.58)))), 24.);
    float stripe = 1.-smoothstep(0.04,0.20,abs(r.x+0.3*r.y-0.72));
    col += soft*float3(0.41,0.33,0.19) + spec*0.7 + stripe*0.37;
    col += fresnel*float3(0.55,0.78,1.) + float3(0.14,0.28,0.56)*smoothstep(0.62,1.,-r.y);
    if (id == 1 && p.z > 0.0) {
        float glint = 1.0-smoothstep(0.02,0.25,abs(r.y-0.60*r.x-0.37));
        col += float3(0.24,0.30,0.34)*glint;
        col += float3(0.01,0.32,0.40)*smoothstep(0.2,0.7,-p.y);
        // White F inlaid in the two wings.
        float2 uv = float2(p.x - 0.18*p.y - 0.038, p.y - 0.26*p.x - 0.014);
        float stem = joinEdges(abs(uv.x+0.148)-0.066, abs(uv.y-0.014)-0.244,0.021);
        float bar = joinEdges(abs(uv.x-0.018)-0.232, abs(uv.y-0.196)-0.062,0.021);
        float mid = max(abs(uv.x+0.04)-0.177, abs(uv.y+0.018)-0.068);
        float f = min(stem,min(bar,mid));
        col = mix(col, float3(0.89,0.97,1.)+0.09*l, 1.-smoothstep(-0.008,0.006,f));
    }
    return saturate(col);
}

float3 finishTint(float3 color, float finish) {
    if (finish == 1.0) return mix(color, color.rbg, 0.72);
    if (finish == 2.0) return mix(color, color.bgr, 0.60);
    if (finish == 3.0) return float3(dot(color, float3(0.23,0.44,0.33)));
    return color;
}

fragment float4 fragmentMain(float4 pixel [[position]], constant float4 &args [[buffer(0)]]) {
    float t = args.x;
    float2 xy = (pixel.xy * args.y - 0.5) * float2(2.29,-2.29);
    float bob = 0.048*sin(t*2.);
    float2 q = xy - float2(0.0,0.018+bob);
    float3 o = float3(q,1.12);
    float3 v = float3(0,0,-1);
    o.xz = rot(o.xz,args.w);
    v.xz = rot(v.xz,args.w);
    float pitch = 0.10 + 0.26*cos(t);
    float yaw = 0.42*sin(t+0.65);
    float roll = 0.074*sin(t-0.3);
    o.xy = rot(o.xy, roll);
    o.xz = rot(o.xz,yaw); v.xz = rot(v.xz,yaw);
    o.yz = rot(o.yz,pitch); v.yz = rot(v.yz,pitch);
    float3 ball = float3(float2(0.56,0.54) + rot(float2(0.304,0.),t+0.87), -0.145);
    float distance = 0.0;
    float2 hit;
    float3 p;
    for (int i=0; i<42; ++i) {
        p = o + v*distance;
        hit = scene(p,ball);
        if (hit.x < 0.0015 || distance > 2.0) break;
        distance += hit.x*0.86;
    }
    float2 s = (xy-float2(0.,-0.912))/float2(0.39+bob,0.068);
    float alpha = (0.18-bob)*exp(-dot(s,s));
    float4 shadow = float4(finishTint(float3(0.03,0.21,0.58),args.z)*alpha,alpha);
    if (hit.x >= 0.0015 || distance > 2.0) return shadow;
    const float e = 0.003;
    const float2 k = float2(1.,-1.);
    float3 n = normalize(k.xyy*scene(p+k.xyy*e,ball).x +
        k.yyx*scene(p+k.yyx*e,ball).x + k.yxy*scene(p+k.yxy*e,ball).x + k.xxx*scene(p+k.xxx*e,ball).x);
    return float4(finishTint(shade(p,n,v,hit.y),args.z),1.);
}
"""
}
