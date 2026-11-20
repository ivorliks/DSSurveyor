import MapKit
import SwiftUI
import CoordSys
import MapModel
import Survey

/// MKMapView 包裝:NLSC 底圖(取代 Apple 底圖)、使用者位置藍點、回報中心座標與縮放。
struct MapViewRepresentable: UIViewRepresentable {
    var controller: MapController

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.showsScale = true
        map.pointOfInterestFilter = .excludingAll
        map.showsUserLocation = controller.locationAuthorized
        map.isRotateEnabled = true
        // 縮放下限:太近時已超出圖磚可放大補足的範圍(約 z22),只會是一片模糊
        map.setCameraZoomRange(MKMapView.CameraZoomRange(minCenterCoordinateDistance: 15), animated: false)
        // 初始視野:還原上次畫面,沒有就顯示臺灣全島
        if let v = controller.initialView {
            let span = 360.0 / pow(2, v.zoom)
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: v.lat, longitude: v.lon),
                                             span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)), animated: false)
        } else {
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 23.7, longitude: 120.95),
                                             span: MKCoordinateSpan(latitudeDelta: 4.2, longitudeDelta: 4.2)), animated: false)
        }
        context.coordinator.installBaseLayer(controller.baseSource, on: map)

        // 量測/繪圖用的點擊:單擊加頂點。需等「雙擊放大」失敗才成立,否則雙擊放大會多出兩個頂點。
        let doubleTap = UITapGestureRecognizer(target: nil, action: nil)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = context.coordinator
        tap.require(toFail: doubleTap)
        map.addGestureRecognizer(doubleTap)
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.showsUserLocation = controller.locationAuthorized && controller.gnssPosition == nil
        context.coordinator.updateGnssMarker(on: map)
        context.coordinator.updateSurveyMarkers(on: map)
        context.coordinator.updateStakeout(on: map)
        context.coordinator.updateDrawing(on: map)
        context.coordinator.updateLocateMarker(on: map)
        if let c = controller.pendingCenterKeepZoom {
            controller.pendingCenterKeepZoom = nil
            map.setCenter(CLLocationCoordinate2D(latitude: c.latDeg, longitude: c.lonDeg), animated: true)
        }
        if let target = controller.pendingCenter {
            controller.pendingCenter = nil
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: target.latDeg, longitude: target.lonDeg),
                                             latitudinalMeters: 120, longitudinalMeters: 120), animated: true)
        }
        if context.coordinator.currentLayer != controller.baseSource {
            context.coordinator.installBaseLayer(controller.baseSource, on: map)
        }
        context.coordinator.updateLayerOverlays(on: map)
        if let b = controller.pendingBounds {
            controller.pendingBounds = nil
            map.setRegion(Self.region(fitting: b), animated: true)
        }
        if let c = controller.pendingCenterZoom {
            controller.pendingCenterZoom = nil
            let span = 360.0 / pow(2, Double(c.zoom))
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon),
                                             span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)), animated: true)
        }
        if controller.pendingGnssRecenter, let p = controller.gnssPosition {
            controller.pendingGnssRecenter = false
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: p.latDeg, longitude: p.lonDeg),
                                             latitudinalMeters: 200, longitudinalMeters: 200), animated: true)
        } else if controller.pendingRecenter {
            controller.pendingRecenter = false
            if let loc = map.userLocation.location {
                map.setRegion(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 300, longitudinalMeters: 300), animated: true)
            } else {
                context.coordinator.recenterOnNextFix = true
            }
        }
    }

    /// 涵蓋範圍加 20% 邊界;範圍極小(單點)時給最小視野。
    static func region(fitting b: LatLonBounds) -> MKCoordinateRegion {
        let center = CLLocationCoordinate2D(latitude: (b.minLat + b.maxLat) / 2, longitude: (b.minLon + b.maxLon) / 2)
        let latSpan = max((b.maxLat - b.minLat) * 1.2, 0.0005)
        let lonSpan = max((b.maxLon - b.minLon) * 1.2, 0.0005)
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: min(latSpan, 170), longitudeDelta: min(lonSpan, 350)))
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        let controller: MapController
        private(set) var currentLayer: BaseSource?
        private var layerOverlays: [LayerOverlay] = []
        private var baseOverlay: MKTileOverlay?
        var recenterOnNextFix = false
        private var gnssAnnotation: MKPointAnnotation?
        private var surveyAnnotations: [UUID: SurveyAnnotation] = [:]
        private var surveySignature = ""
        private var stakeoutAnnotation: StakeoutAnnotation?
        private var guideLine: MKPolyline?
        private var routeOverlay: MKOverlay?
        private var routeSignature = ""
        private var drawingLine: MKPolyline?
        private var drawingPolygon: MKPolygon?
        private var drawingVertexAnnotations: [DrawVertexAnnotation] = []
        private var drawingSignature = ""
        private var locateAnnotation: LocateAnnotation?
        private var followedOnce = false

        init(_ controller: MapController) { self.controller = controller }

        func installBaseLayer(_ source: BaseSource, on map: MKMapView) {
            if let old = baseOverlay { map.removeOverlay(old) }
            // 離線檔打不開(被刪、損毀)時退回線上電子地圖,不留下空白地圖。
            let overlay = source.makeOverlay() ?? NlscLayer.emap.makeOverlay()
            map.insertOverlay(overlay, at: 0, level: .aboveLabels)
            baseOverlay = overlay
            currentLayer = source
        }

        /// 圖層疊圖依清單順序加在底圖之上(同層級後加者在上);集合、順序或顏色改變時整批重建,
        /// 之後放樣路線要重新加回,才不會被圖層蓋住。
        func updateLayerOverlays(on map: MKMapView) {
            let specs = controller.layerOverlays
            let current = layerOverlays.map { ($0.layerID, $0.colorARGB, $0.lineWidth) }
            let wanted = specs.map { ($0.id, $0.colorARGB, $0.lineWidth) }
            guard current.count != wanted.count || zip(current, wanted).contains(where: { $0 != $1 }) else { return }

            map.removeOverlays(layerOverlays)
            layerOverlays = specs.map { LayerOverlay(layerID: $0.id, prepared: $0.prepared, colorARGB: $0.colorARGB, lineWidth: $0.lineWidth) }
            for o in layerOverlays { map.addOverlay(o, level: .aboveLabels) }

            if let r = routeOverlay { map.removeOverlay(r); routeOverlay = nil }
            routeSignature = ""
        }

        /// 更新 GNSS 定位標記;跟隨模式下,定位點離開畫面中央 60% 範圍才拉回置中(不會每筆都置中而無法自行拖曳地圖)。
        func updateGnssMarker(on map: MKMapView) {
            guard let p = controller.gnssPosition else {
                if let a = gnssAnnotation { map.removeAnnotation(a); gnssAnnotation = nil }
                followedOnce = false
                return
            }
            let coord = CLLocationCoordinate2D(latitude: p.latDeg, longitude: p.lonDeg)
            if let a = gnssAnnotation {
                a.coordinate = coord
                (map.view(for: a) as? GnssMarkerView)?.quality = controller.gnssQuality
            } else {
                let a = MKPointAnnotation()
                a.coordinate = coord
                gnssAnnotation = a
                map.addAnnotation(a)
            }
            guard controller.followGnss else { return }
            if !followedOnce {
                followedOnce = true
                map.setRegion(MKCoordinateRegion(center: coord, latitudinalMeters: 200, longitudinalMeters: 200), animated: true)
                return
            }
            let pt = map.convert(coord, toPointTo: map)
            let b = map.bounds
            let safe = b.insetBy(dx: b.width * 0.2, dy: b.height * 0.2)
            if !safe.contains(pt) { map.setCenter(coord, animated: true) }
        }

        /// 依測量點清單增減標記;代碼順序變動時重算顏色。
        func updateSurveyMarkers(on map: MKMapView) {
            let points = controller.surveyPoints
            let signature = "\(points.count)|\(points.last?.id.uuidString ?? "")|\(controller.surveyCodes.joined(separator: ","))"
            guard signature != surveySignature else { return }
            surveySignature = signature

            let wanted = Set(points.map(\.id))
            let stale = surveyAnnotations.filter { !wanted.contains($0.key) }
            map.removeAnnotations(Array(stale.values))
            stale.keys.forEach { surveyAnnotations.removeValue(forKey: $0) }

            var added: [SurveyAnnotation] = []
            for p in points where surveyAnnotations[p.id] == nil {
                let a = SurveyAnnotation(point: p)
                surveyAnnotations[p.id] = a
                added.append(a)
            }
            map.addAnnotations(added)

            for a in surveyAnnotations.values {
                (map.view(for: a) as? MKMarkerAnnotationView)?.markerTintColor = color(for: a)
            }
        }

        // MARK: 量測/繪圖

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc func handleTap(_ g: UITapGestureRecognizer) {
            guard controller.drawingActive, let map = g.view as? MKMapView else { return }
            let pt = g.location(in: map)
            // 點到測量點標記時吸附到該點(以已記錄的點當頂點);其他標記忽略,一律取點擊位置
            var hit = map.hitTest(pt, with: nil)
            while let v = hit, !(v is MKAnnotationView) { hit = v.superview }
            let coord: CLLocationCoordinate2D
            if let av = hit as? MKAnnotationView, let survey = av.annotation as? SurveyAnnotation {
                coord = survey.coordinate
            } else {
                coord = map.convert(pt, toCoordinateFrom: map)
            }
            controller.onMapTap?(LatLon(lonDeg: coord.longitude, latDeg: coord.latitude))
        }

        /// 繪圖預覽:黃色線/面 + 編號頂點。頂點變動時整組重建(頂點數很少)。
        func updateDrawing(on map: MKMapView) {
            let v = controller.drawingVertices
            let sig = "\(controller.drawingActive)|\(controller.drawingClosed)|\(v.count)|\(v.last.map { "\($0.lonDeg),\($0.latDeg)" } ?? "")"
            guard sig != drawingSignature else { return }
            drawingSignature = sig

            if let l = drawingLine { map.removeOverlay(l); drawingLine = nil }
            if let p = drawingPolygon { map.removeOverlay(p); drawingPolygon = nil }
            map.removeAnnotations(drawingVertexAnnotations)
            drawingVertexAnnotations = []
            guard controller.drawingActive, !v.isEmpty else { return }

            let coords = v.map { CLLocationCoordinate2D(latitude: $0.latDeg, longitude: $0.lonDeg) }
            if v.count >= 2 {
                if controller.drawingClosed && v.count >= 3 {
                    let pg = MKPolygon(coordinates: coords, count: coords.count)
                    drawingPolygon = pg
                    map.addOverlay(pg, level: .aboveLabels)
                } else {
                    let ln = MKPolyline(coordinates: coords, count: coords.count)
                    drawingLine = ln
                    map.addOverlay(ln, level: .aboveLabels)
                }
            }
            drawingVertexAnnotations = coords.enumerated().map { DrawVertexAnnotation(index: $0.offset + 1, coordinate: $0.element) }
            map.addAnnotations(drawingVertexAnnotations)
        }

        func updateLocateMarker(on map: MKMapView) {
            guard let m = controller.locateMarker else {
                if let a = locateAnnotation { map.removeAnnotation(a); locateAnnotation = nil }
                return
            }
            let c = CLLocationCoordinate2D(latitude: m.latDeg, longitude: m.lonDeg)
            if let a = locateAnnotation {
                if a.coordinate.latitude != c.latitude || a.coordinate.longitude != c.longitude { a.coordinate = c }
            } else {
                let a = LocateAnnotation()
                a.coordinate = c
                a.title = String(localized: "地標")
                locateAnnotation = a
                map.addAnnotation(a)
            }
        }

        /// 放樣:目標標記、線/面路線,以及從目前 GNSS 位置指向目標的導引線。
        /// 疊圖一律加在 `.aboveLabels` 層(底圖圖磚也在這層,後加者在上)。
        func updateStakeout(on map: MKMapView) {
            guard let target = controller.stakeoutTarget else {
                if let a = stakeoutAnnotation { map.removeAnnotation(a); stakeoutAnnotation = nil }
                if let l = guideLine { map.removeOverlay(l); guideLine = nil }
                if let r = routeOverlay { map.removeOverlay(r); routeOverlay = nil; routeSignature = "" }
                return
            }
            let coord = CLLocationCoordinate2D(latitude: target.latDeg, longitude: target.lonDeg)
            if let a = stakeoutAnnotation {
                if a.coordinate.latitude != coord.latitude || a.coordinate.longitude != coord.longitude { a.coordinate = coord }
            } else {
                let a = StakeoutAnnotation()
                a.coordinate = coord
                a.title = String(localized: "放樣目標")
                stakeoutAnnotation = a
                map.addAnnotation(a)
            }

            let route = controller.stakeoutRoute
            let sig = route.isEmpty ? "" : "\(route.count)|\(controller.stakeoutClosed)|\(route[0].lonDeg),\(route[0].latDeg)"
            if sig != routeSignature {
                if let r = routeOverlay { map.removeOverlay(r); routeOverlay = nil }
                routeSignature = sig
                if !route.isEmpty {
                    let coords = route.map { CLLocationCoordinate2D(latitude: $0.latDeg, longitude: $0.lonDeg) }
                    let overlay: MKOverlay = controller.stakeoutClosed ? MKPolygon(coordinates: coords, count: coords.count)
                                                                       : MKPolyline(coordinates: coords, count: coords.count)
                    routeOverlay = overlay
                    map.addOverlay(overlay, level: .aboveLabels)
                }
            }

            if let l = guideLine { map.removeOverlay(l); guideLine = nil }
            if let p = controller.gnssPosition {
                let pts = [CLLocationCoordinate2D(latitude: p.latDeg, longitude: p.lonDeg), coord]
                let line = MKPolyline(coordinates: pts, count: 2)
                guideLine = line
                map.addOverlay(line, level: .aboveLabels)
            }
        }

        private func color(for a: SurveyAnnotation) -> UIColor {
            SurveyCodeColors.color(for: a.code, codes: controller.surveyCodes)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let survey = annotation as? SurveyAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "survey") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: survey, reuseIdentifier: "survey")
                view.annotation = survey
                view.markerTintColor = color(for: survey)
                view.glyphImage = UIImage(systemName: "circle.fill")
                view.clusteringIdentifier = "survey"
                view.canShowCallout = true
                let stakeButton = UIButton(type: .system)
                stakeButton.setImage(UIImage(systemName: "scope"), for: .normal)
                stakeButton.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
                stakeButton.accessibilityLabel = String(localized: "放樣")
                view.rightCalloutAccessoryView = stakeButton
                view.titleVisibility = .adaptive
                return view
            }
            if let vertex = annotation as? DrawVertexAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "drawvertex") as? DrawVertexView)
                    ?? DrawVertexView(annotation: vertex, reuseIdentifier: "drawvertex")
                view.annotation = vertex
                view.number = vertex.index
                return view
            }
            if annotation is LocateAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "locate") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "locate")
                view.annotation = annotation
                view.markerTintColor = .systemPurple
                view.glyphImage = UIImage(systemName: "mappin")
                view.displayPriority = .required
                return view
            }
            if annotation is StakeoutAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "stakeout") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "stakeout")
                view.annotation = annotation
                view.markerTintColor = .systemRed
                view.glyphImage = UIImage(systemName: "flag.fill")
                view.displayPriority = .required
                return view
            }
            if annotation is MKClusterAnnotation { return nil }
            guard annotation === gnssAnnotation else { return nil }
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "gnss") as? GnssMarkerView)
                ?? GnssMarkerView(annotation: annotation, reuseIdentifier: "gnss")
            view.annotation = annotation
            view.quality = controller.gnssQuality
            return view
        }

        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView, calloutAccessoryControlTapped control: UIControl) {
            if let a = view.annotation as? SurveyAnnotation { controller.onStakeoutPoint?(a.pointID) }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay === drawingLine, let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = UIColor(red: 1, green: 0.84, blue: 0.04, alpha: 1)
                r.lineWidth = 4
                return r
            }
            if overlay === drawingPolygon, let pg = overlay as? MKPolygon {
                let r = MKPolygonRenderer(polygon: pg)
                r.strokeColor = UIColor(red: 1, green: 0.84, blue: 0.04, alpha: 1)
                r.lineWidth = 4
                r.fillColor = UIColor(red: 1, green: 0.84, blue: 0.04, alpha: 0.18)
                return r
            }
            if overlay === guideLine, let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = .systemRed
                r.lineWidth = 3
                r.lineDashPattern = [8, 6]
                return r
            }
            if let polygon = overlay as? MKPolygon {
                let r = MKPolygonRenderer(polygon: polygon)
                r.strokeColor = .systemOrange
                r.lineWidth = 3
                r.fillColor = UIColor.systemOrange.withAlphaComponent(0.08)
                return r
            }
            if let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = .systemOrange
                r.lineWidth = 3
                return r
            }
            if let layer = overlay as? LayerOverlay { return LayerOverlayRenderer(overlay: layer) }
            if let tiles = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tiles) }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            let c = mapView.centerCoordinate
            controller.center = LatLon(lonDeg: c.longitude, latDeg: c.latitude)
            // 以經度跨距估算 Web Mercator 縮放層級
            let span = max(mapView.region.span.longitudeDelta, 1e-6)
            controller.zoomLevel = log2(360.0 / span)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let c = mapView.centerCoordinate
            let span = max(mapView.region.span.longitudeDelta, 1e-6)
            controller.onViewSettled?(LatLon(lonDeg: c.longitude, latDeg: c.latitude), log2(360.0 / span))
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard recenterOnNextFix, let loc = userLocation.location else { return }
            recenterOnNextFix = false
            mapView.setRegion(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 300, longitudinalMeters: 300), animated: true)
        }
    }
}

/// GNSS 定位標記:圓點顏色依定位品質(與畫面上方徽章同一套慣例)。
final class GnssMarkerView: MKAnnotationView {
    var quality: Int? { didSet { setNeedsDisplay() } }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        backgroundColor = .clear
        displayPriority = .required
        canShowCallout = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var fill: UIColor {
        switch quality {
        case 4: return .systemGreen
        case 5: return .systemYellow
        case 2: return .systemOrange
        case 1: return .systemRed
        default: return .systemGray
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.4).cgColor)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setFillColor(fill.cgColor)
        ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
    }
}

/// 測量點標記:標題=點名,副標題=代碼。
final class SurveyAnnotation: MKPointAnnotation {
    let pointID: UUID
    let code: String

    init(point: SurveyPoint) {
        pointID = point.id
        code = point.code
        super.init()
        coordinate = CLLocationCoordinate2D(latitude: point.position.latDeg, longitude: point.position.lonDeg)
        title = point.name
        subtitle = point.code.isEmpty ? nil : point.code
    }
}

/// 放樣目標標記。
final class StakeoutAnnotation: MKPointAnnotation {}

/// 量測/繪圖頂點標記(編號)。
final class DrawVertexAnnotation: MKPointAnnotation {
    let index: Int

    init(index: Int, coordinate: CLLocationCoordinate2D) {
        self.index = index
        super.init()
        self.coordinate = coordinate
    }
}

/// 黃底黑字的編號圓點。
final class DrawVertexView: MKAnnotationView {
    var number = 0 { didSet { setNeedsDisplay() } }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        backgroundColor = .clear
        displayPriority = .required
        canShowCallout = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(UIColor(red: 1, green: 0.84, blue: 0.04, alpha: 1).cgColor)
        ctx.fillEllipse(in: rect.insetBy(dx: 1, dy: 1))
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
        let text = "\(number)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.black]
        let size = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
    }
}

/// 座標定位留下的地標。
final class LocateAnnotation: MKPointAnnotation {}
