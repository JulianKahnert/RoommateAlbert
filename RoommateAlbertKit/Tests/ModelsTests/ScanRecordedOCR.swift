import CoreGraphics
import Models

/// Vision output recorded from the example photos: strings, confidences and boxes, no pixels.
///
/// Recorded with `RecognizeTextRequest` (accurate, no language correction) and `DetectBarcodesRequest`
/// on the photo scaled to 2048 pixels, the pipeline's recognition size.
enum RecordedScan {
    /// Gas meter BK4, serial 14305921 (also as an Interleaved 2 of 5 barcode); drums show 43371.61x.
    static let gasMeter = RecordedPhoto(
        texts: [
            text("kromy/", 1.00, 0.097, 0.514, 0.093, 0.029),
            text("schroder", 1.00, 0.097, 0.501, 0.115, 0.020),
            text("Qmax 6 m/h", 1.00, 0.102, 0.479, 0.113, 0.020),
            text("BK 4", 1.00, 0.253, 0.513, 0.097, 0.031),
            text("1999", 1.00, 0.317, 0.488, 0.050, 0.017),
            text("14305921", 1.00, 0.424, 0.484, 0.193, 0.030),
            text("Q min 0,04 m~/h", 1.00, 0.105, 0.465, 0.129, 0.016),
            text("2,0 dma", 1.00, 0.119, 0.446, 0.099, 0.019),
            text("G4", 0.50, 0.264, 0.485, 0.028, 0.010),
            text("087", 1.00, 0.269, 0.473, 0.036, 0.008),
            text("(7.122.43", 1.00, 0.261, 0.450, 0.083, 0.019),
            text("P max 0,1 bar", 1.00, 0.107, 0.428, 0.105, 0.019),
            text("1 imp₴ 0,01 m3", 1.00, 0.107, 0.411, 0.130, 0.023),
            text("DIN - DVGW - Reg. - Nr.GK96e01ti", 1.00, 0.408, 0.424, 0.229, 0.023),
            text("4 3 3 7 1,9 1E", 1.00, 0.176, 0.365, 0.373, 0.055),
            text("m3", 1.00, 0.569, 0.390, 0.058, 0.031),
            text("Elster Handel GmbH Mainz", 1.00, 0.141, 0.338, 0.358, 0.036),
            text("14305921", 1.00, 0.542, 0.360, 0.075, 0.013),
            text("Annung", 1.00, 0.223, 0.166, 0.041, 0.041),
            text("Olmenkamp -", 1.00, 0.245, 0.198, 0.083, 0.048),
            text("12", 1.00, 0.311, 0.219, 0.022, 0.013),
            text("2010", 1.00, 0.298, 0.191, 0.049, 0.027),
            text("2003", 1.00, 0.359, 0.201, 0.046, 0.019),
            text("10", 1.00, 0.244, 0.156, 0.017, 0.015),
            text("200g", 1.00, 0.268, 0.154, 0.026, 0.034),
            text("Chec", 1.00, 0.311, 0.135, 0.078, 0.019),
            text("SODE", 1.00, 0.417, 0.131, 0.025, 0.027),
            text("BooZ", 0.30, 0.269, 0.114, 0.037, 0.032),
            text("<o0Z", 0.50, 0.314, 0.100, 0.042, 0.012),
            text("249. 63915 OI0", 0.50, 0.303, 0.070, 0.104, 0.014),
            text("2004", 1.00, 0.412, 0.167, 0.035, 0.034),
            text("9002", 1.00, 0.366, 0.097, 0.052, 0.030),
            text("Wurg, Tel. O 5 51", 1.00, 0.400, 0.073, 0.082, 0.066)
        ],
        barcodes: [RecognizedBarcode(payload: "14305921", symbology: "i2of5", boundingBox: .zero)]
    )

    /// Hot water meter, serial 4017093105 (also as a Data Matrix); drums show 00076.243.
    static let hotWaterMeter = RecordedPhoto(
        texts: [
            text("SUEVO", 1.00, 0.269, 0.690, 0.073, 0.020),
            text("2023", 1.00, 0.262, 0.666, 0.078, 0.026),
            text("TRINNIT", 1.00, 0.439, 0.704, 0.117, 0.017),
            text("CE M23", 1.00, 0.428, 0.663, 0.169, 0.038),
            text("UODO", 1.00, 0.264, 0.648, 0.078, 0.021),
            text("6 0101719/21433", 1.00, 0.257, 0.589, 0.308, 0.046),
            text("m°", 1.00, 0.578, 0.613, 0.050, 0.027),
            text("4017093105", 1.00, 0.160, 0.557, 0.201, 0.023),
            text("• Q, 2.5m/h T30/90 AР6З", 1.00, 0.460, 0.566, 0.241, 0.036),
            text("HTR80 VTR63", 1.00, 0.522, 0.553, 0.178, 0.022)
        ],
        barcodes: [RecognizedBarcode(payload: "4017093105", symbology: "dataMatrix", boundingBox: .zero)]
    )

    /// Electricity meter E320, serial 4KRT0291756208; the LCD shows 1.8.0, its digits were not read.
    static let electricityMeter = RecordedPhoto(
        texts: [
            text("/CАT. TА 1000MA", 1.00, 0.026, 0.789, 0.027, 0.210),
            text("Landis+Gyr AG, Alte Steinhausorstr. 18, CH-6330 Cham", 1.00, 0.012, 0.300, 0.020, 0.469),
            text("-anois", 1.00, 0.056, 0.722, 0.079, 0.021),
            text("Gvr+", 1.00, 0.098, 0.688, 0.056, 0.038),
            text("E320-AM3D.A3A.A0-S1B-S3", 1.00, 0.202, 0.674, 0.231, 0.050),
            text("Zweirichtungszähler", 1.00, 0.200, 0.652, 0.167, 0.045),
            text("4KRT0291756208", 1.00, 0.080, 0.610, 0.158, 0.037),
            text("3x230V/400V 50 Hz IP 54", 1.00, 0.081, 0.576, 0.237, 0.036),
            text("0,25-5(100)A Klasse A", 1.00, 0.079, 0.545, 0.208, 0.034),
            text("-25°C...+70°C 6kV (Ri) UC2", 1.00, 0.078, 0.507, 0.254, 0.041),
            text("CE M24 1259", 1.00, 0.081, 0.463, 0.197, 0.051),
            text("1.8.0", 1.00, 0.358, 0.508, 0.052, 0.038),
            text("NFO", 1.00, 0.358, 0.473, 0.027, 0.019),
            text("VDE-40054036", 1.00, 0.153, 0.434, 0.127, 0.026),
            text("DE-M24 0102", 1.00, 0.078, 0.390, 0.200, 0.042),
            text("/DE-40054037 EN 50470-3", 1.00, 0.084, 0.363, 0.245, 0.021),
            text("5000 Imp./kWh", 1.00, 0.579, 0.620, 0.102, 0.034),
            text("kW in", 0.30, 0.593, 0.493, 0.064, 0.031),
            text("71840265", 1.00, 0.516, 0.373, 0.070, 0.020),
            text("4 KRT02 9175 6208", 1.00, 0.447, 0.332, 0.202, 0.033),
            text("2024", 1.00, 0.300, 0.317, 0.036, 0.019),
            text("13 4000", 1.00, 0.129, 0.295, 0.052, 0.014),
            text("Server ID:", 1.00, 0.728, 0.525, 0.059, 0.021),
            text("7B-03-9E", 1.00, 0.728, 0.508, 0.055, 0.019),
            text("Public key:", 1.00, 0.728, 0.458, 0.062, 0.021),
            text("7C41 9eb2 0Fa6 83d5", 1.00, 0.728, 0.433, 0.091, 0.017),
            text("5E92 b30A 71C4 D86F", 1.00, 0.728, 0.419, 0.091, 0.012),
            text("B806 4a1D e5F2 39c7", 1.00, 0.728, 0.402, 0.091, 0.013),
            text("2D75 c8E1 04bA 6f93", 1.00, 0.728, 0.385, 0.091, 0.012),
            text("c4A8 7f20 91Dd 3e56", 1.00, 0.728, 0.369, 0.091, 0.013),
            text("96F1 2bC7 8a40 E35d", 1.00, 0.728, 0.352, 0.091, 0.012),
            text("0aD3 e659 B2f8 17C4", 1.00, 0.728, 0.335, 0.091, 0.013),
            text("E127 d4B9 60a5 8cF3", 1.00, 0.728, 0.319, 0.089, 0.012)
        ],
        barcodes: []
    )

    /// Cold water meter, serial 6 HTL41 7788 2056 (also as a Data Matrix); drums show 00294.
    static let coldWaterMeter = RecordedPhoto(
        texts: [
            text("MÁP 16", 1.00, 0.650, 0.721, 0.080, 0.056),
            text("M1001", 1.00, 0.634, 0.706, 0.060, 0.038),
            text("CE", 1.00, 0.741, 0.642, 0.071, 0.065),
            text("M 23", 1.00, 0.779, 0.584, 0.032, 0.056),
            text("0102", 1.00, 0.758, 0.511, 0.063, 0.067),
            text("DE-14-MI001-PTB00IŚ", 1.00, 0.727, 0.525, 0.048, 0.149),
            text("100294m", 1.00, 0.420, 0.617, 0.245, 0.066),
            text("& 0.0 0+", 0.30, 0.526, 0.507, 0.059, 0.019),
            text("6 HTL41 7788 2056", 1.00, 0.542, 0.371, 0.256, 0.146),
            text("EWE R80", 1.00, 0.603, 0.420, 0.134, 0.086)
        ],
        barcodes: [RecognizedBarcode(payload: "6HTL4177882056", symbology: "dataMatrix", boundingBox: .zero)]
    )

    /// Electricity meter E320 below its smart meter gateway, whose Code 128 barcode is the gateway ID.
    static let electricityMeterWithGateway = RecordedPhoto(
        texts: [
            text("18, CH-6330 C)", 1.00, 0.064, 0.681, 0.011, 0.054),
            text("Landis", 1.00, 0.088, 0.727, 0.071, 0.015),
            text("Gvr*", 1.00, 0.125, 0.715, 0.042, 0.017),
            text("E320-AM3D.A3A.A0-S1B-Są", 1.00, 0.202, 0.715, 0.190, 0.020),
            text("Zweirichtungszähler", 1.00, 0.202, 0.704, 0.135, 0.019),
            text("4KRT0291756208", 1.00, 0.111, 0.681, 0.123, 0.017),
            text("3x230V/400V", 1.00, 0.111, 0.670, 0.089, 0.013),
            text("50 Hz IP 54", 1.00, 0.206, 0.667, 0.092, 0.012),
            text("0,25-5(100)A Klasse A", 1.00, 0.111, 0.651, 0.162, 0.018),
            text("-25°C...+70°C 6kV (RI) UC2", 1.00, 0.113, 0.636, 0.196, 0.019),
            text("CЄ M24 1259", 1.00, 0.111, 0.614, 0.157, 0.025),
            text("1,8.0", 1.00, 0.328, 0.635, 0.044, 0.021),
            text("NFO", 1.00, 0.328, 0.621, 0.025, 0.008),
            text("VDE-40054036", 1.00, 0.166, 0.602, 0.101, 0.015),
            text("DE-M24 0102", 1.00, 0.111, 0.581, 0.154, 0.020),
            text("VDE-40054037", 1.00, 0.114, 0.571, 0.100, 0.010),
            text("EN 50470-3", 1.00, 0.228, 0.571, 0.081, 0.010),
            text("2024", 1.00, 0.281, 0.548, 0.031, 0.010),
            text("5000 Imp./kWh", 1.00, 0.519, 0.694, 0.096, 0.016),
            text("1414EwN", 0.30, 0.425, 0.627, 0.164, 0.033),
            text("5859łął", 1.00, 0.447, 0.598, 0.131, 0.032),
            text("71840265", 1.00, 0.461, 0.571, 0.067, 0.010),
            text("4 KRT02 9175 6208", 1.00, 0.397, 0.550, 0.186, 0.019),
            text("Server ID", 1.00, 0.658, 0.648, 0.056, 0.010),
            text("7B-03-9E-", 1.00, 0.658, 0.638, 0.058, 0.010),
            text("Pubilc koy:", 1.00, 0.657, 0.611, 0.063, 0.015),
            text("71840392", 1.00, 0.299, 0.266, 0.077, 0.017),
            text("QT07 3194 6205", 1.00, 0.294, 0.236, 0.099, 0.017),
            text("SMGW-K-2A-111-30", 1.00, 0.274, 0.227, 0.124, 0.020),
            text("DE-M|24°", 1.00, 0.439, 0.225, 0.100, 0.025),
            text("DE-18-M-PT8-0041", 1.00, 0.435, 0.209, 0.105, 0.020),
            text("HAN", 0.50, 0.483, 0.192, 0.044, 0.010),
            text("APPC", 0.30, 0.112, 0.095, 0.163, 0.042),
            text("LTE Smart Meter Gateway", 1.00, 0.107, 0.078, 0.195, 0.030),
            text("SIGNAL", 1.00, 0.324, 0.139, 0.078, 0.019),
            text("RX / TX", 1.00, 0.325, 0.121, 0.056, 0.013),
            text("STATUS", 1.00, 0.323, 0.099, 0.059, 0.018),
            text("PWR", 1.00, 0.406, 0.168, 0.037, 0.015),
            text("TLS", 1.00, 0.411, 0.150, 0.028, 0.010),
            text("LMC", 1.00, 0.408, 0.127, 0.031, 0.013),
            text("WMT", 1.00, 0.404, 0.107, 0.042, 0.016)
        ],
        barcodes: [RecognizedBarcode(payload: "EXQT0731946205", symbology: "code128", boundingBox: .zero)]
    )
}

struct RecordedPhoto {
    var texts: [RecognizedText]
    var barcodes: [RecognizedBarcode]
}

private func text(_ string: String, _ confidence: Double, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> RecognizedText {
    RecognizedText(string: string, confidence: confidence, boundingBox: CGRect(x: x, y: y, width: width, height: height))
}
