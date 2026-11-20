import XCTest
@testable import CoordSys

/// Cube-a SP 檔:真實樣本(項目 20260430_97)讀入再寫出要逐位元組相同;參數對應與不支援區塊的處理。
final class CubeSpFileTests: XCTestCase {
    /// 由 S24 上 Cube-a 7.2 的項目 20260430_97 唯讀複製(4140 bytes,sha256 4be86fc7…)。
    static let sample = """
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<HEAD>
<LimitDate>
<Limit_Year>2012</Limit_Year>
<Limit_Month>1</Limit_Month>
<Limit_Day>1</Limit_Day>
</LimitDate>
<CoordinateSystem>
<Ver>1.0.1.1</Ver>
<Name>20260430_97</Name>
<CoordinateSystem_EllipsoidParameter>
<Name>GRS80</Name>
<Axis>6378137.000000000000000</Axis>
<ReciprocalofFlatRate>298.257222101000000</ReciprocalofFlatRate>
</CoordinateSystem_EllipsoidParameter>
<CoordinateSystem_ProjectParameter>
<Type>221</Type>
<CentralMeridian>2.111848394913139</CentralMeridian>
<Tx>0.000000000000000</Tx>
<Ty>250000.000000000000000</Ty>
<TK>0.999900000000000</TK>
<ProjectionHeight>0.000000000000000</ProjectionHeight>
<ReferenceLatitude>0.000000000000000</ReferenceLatitude>
<Parallel1>0.000000000000000</Parallel1>
<Parallel2>0.000000000000000</Parallel2>
<Azimuth>0.000000000000000</Azimuth>
<GridAngle>0.000000000000000</GridAngle>
<South>0</South>
</CoordinateSystem_ProjectParameter>
<CoordinateSystem_SevenParameter>
<Use>0</Use>
<Mode>0</Mode>
<DX>0.000000000000000</DX>
<DY>0.000000000000000</DY>
<DZ>0.000000000000000</DZ>
<RX>0.000000000000000</RX>
<RY>0.000000000000000</RY>
<RZ>0.000000000000000</RZ>
<K>0.000000000000000</K>
</CoordinateSystem_SevenParameter>
<CoordinateSystem_FourParameter>
<Use>0</Use>
<Cx>0.000000000000000</Cx>
<Cy>0.000000000000000</Cy>
<Ca>0.000000000000000</Ca>
<Ck>0.000000000000000</Ck>
<Orgx>0.000000000000000</Orgx>
<Orgy>0.000000000000000</Orgy>
</CoordinateSystem_FourParameter>
<CoordinateSystem_HeightFittingParameter>
<Use>0</Use>
<a0>0.000000000000000</a0>
<a1>0.000000000000000</a1>
<a2>0.000000000000000</a2>
<a3>0.000000000000000</a3>
<a4>0.000000000000000</a4>
<a5>0.000000000000000</a5>
<x0>0.000000000000000</x0>
<y0>0.000000000000000</y0>
</CoordinateSystem_HeightFittingParameter>
<CoordinateSystem_CorrectParameter>
<Use>1</Use>
<Dx>244.093527505174280</Dx>
<Dy>-1.376185107597848</Dy>
<Dh>-19.569999999999993</Dh>
</CoordinateSystem_CorrectParameter>
<VerticalParameter>
<Use>0</Use>
<Mode>1</Mode>
<Orgx>0.000000000000000</Orgx>
<Orgy>0.000000000000000</Orgy>
<DH>0.000000000000000</DH>
<NorthSlope>0.000000000000000</NorthSlope>
<EastSlope>0.000000000000000</EastSlope>
</VerticalParameter>
<GeoidPar>
<Use>0</Use>
<Mode>0</Mode>
<GeoidFile></GeoidFile>
</GeoidPar>
<ITRF>
<Use>0</Use>
<Type>0</Type>
<SrcEph>2000.000000000000000</SrcEph>
<InputVelocity>0</InputVelocity>
<VelocityX>0.000000000000000</VelocityX>
<VelocityY>0.000000000000000</VelocityY>
<VelocityZ>0.000000000000000</VelocityZ>
</ITRF>
</CoordinateSystem>
<CoordinateSystemEx>
<UUID>b031d32f-c79e-4d99-b5ec-2b45c6925b8a</UUID>
<Country></Country>
<OriginalRSUUID>b031d32f-c79e-4d99-b5ec-2b45c6925b8a</OriginalRSUUID>
<ExtraDataUUID>c6716bdd-9f6f-411a-b7f7-f1fddde37ea8</ExtraDataUUID>
<LocalizationType>100</LocalizationType>
<OnePtLocalization>
<Version>1.0.0</Version>
<Use>0</Use>
<AdjustHeightsToLocal>0</AdjustHeightsToLocal>
<MakeAvgOfScaleFactors>0</MakeAvgOfScaleFactors>
<ZoneRadiusForScaleFactorAveragingDeg>1.000000000000000</ZoneRadiusForScaleFactorAveragingDeg>
<Computed>0</Computed>
<gblRefPointName></gblRefPointName>
<gblRefPointLat>NaN</gblRefPointLat>
<gblRefPointLon>NaN</gblRefPointLon>
<gblRefPointHEll>NaN</gblRefPointHEll>
<gblRefPointE>NaN</gblRefPointE>
<gblRefPointN>NaN</gblRefPointN>
<gblRefPointZ>NaN</gblRefPointZ>
<lclRefPointE>0.000000000000000</lclRefPointE>
<lclRefPointN>0.000000000000000</lclRefPointN>
<lclRefPointZ>0.000000000000000</lclRefPointZ>
<gblDirPointName></gblDirPointName>
<gblDirPointLat>NaN</gblDirPointLat>
<gblDirPointLon>NaN</gblDirPointLon>
<gblDirPointHEll>NaN</gblDirPointHEll>
<gblDirPointE>NaN</gblDirPointE>
<gblDirPointN>NaN</gblDirPointN>
<gblDirPointZ>NaN</gblDirPointZ>
<lclDirPointE>NaN</lclDirPointE>
<lclDirPointN>NaN</lclDirPointN>
<lclDirPointZ>NaN</lclDirPointZ>
<earthRadius>6371008.800000000000000</earthRadius>
<gridScaleFactor>1.000000000000000</gridScaleFactor>
<heightScaleFactor>1.000000000000000</heightScaleFactor>
<combinedScaleFactor>1.000000000000000</combinedScaleFactor>
<rotAngleCW>0.000000000000000</rotAngleCW>
</OnePtLocalization>
</CoordinateSystemEx>
</HEAD>

"""

    private var sampleData: Data { Data(Self.sample.utf8) }

    func testSampleRoundTripsByteForByte() throws {
        XCTAssertEqual(4140, sampleData.count)
        XCTAssertEqual(sampleData, try CubeSpFile(data: sampleData).data())
    }

    func testSampleMapsToTm121WithShift() throws {
        let cs = try CubeSpFile(data: sampleData).coordinateSystem()
        XCTAssertEqual("20260430_97", cs.name)
        XCTAssertEqual(Ellipsoid.grs80, cs.ellipsoid)
        let tm = try XCTUnwrap(cs.transverseMercator)
        XCTAssertEqual(121, tm.centralMeridianDeg, accuracy: 1e-12)
        XCTAssertEqual(0.9999, tm.scaleFactor)
        XCTAssertEqual(250_000, tm.falseEasting, "Ty 是東加常數")
        XCTAssertEqual(0, tm.falseNorthing, "Tx 是北加常數")
        XCTAssertEqual(GridShift(dN: 244.093527505174280, dE: -1.376185107597848, dH: -19.569999999999993), cs.shift)
    }

    func testWritingSystemBackIntoSampleKeepsOtherBlocks() throws {
        let original = try CubeSpFile(data: sampleData)
        let rewritten = try CubeSpFile(try original.coordinateSystem(), template: original)
        XCTAssertEqual(sampleData, rewritten.data(), "參數沒變時寫回去應與原檔相同")
    }

    func testNewFileFromPresetReadsBack() throws {
        let sp = try CubeSpFile(.twd97TM2(centralMeridian: 119))
        let text = String(decoding: sp.data(), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>\n<HEAD>\n<LimitDate>"))
        XCTAssertTrue(text.contains("<CentralMeridian>2.076941809873252</CentralMeridian>"))
        XCTAssertTrue(text.contains("<gblRefPointLat>NaN</gblRefPointLat>"))
        let back = try CubeSpFile(data: sp.data()).coordinateSystem()
        XCTAssertEqual(back.transverseMercator?.centralMeridianDeg ?? 0, 119, accuracy: 1e-12)
        XCTAssertNil(back.shift)
    }

    func testUnsupportedBlocksAreReported() throws {
        let seven = Self.sample.replacingOccurrences(of: "<CoordinateSystem_SevenParameter>\n<Use>0</Use>",
                                                     with: "<CoordinateSystem_SevenParameter>\n<Use>1</Use>")
        XCTAssertThrowsError(try CubeSpFile(data: Data(seven.utf8)).coordinateSystem()) {
            XCTAssertEqual(CubeSpFile.SpError.unsupported(["七參數"]), $0 as? CubeSpFile.SpError)
        }
        XCTAssertThrowsError(try CubeSpFile(.wgs84Geographic)) { XCTAssertEqual(.notExpressible, $0 as? CubeSpFile.SpError) }
        XCTAssertThrowsError(try CubeSpFile(.twd67TM2(centralMeridian: 121))) { XCTAssertEqual(.notExpressible, $0 as? CubeSpFile.SpError) }
        XCTAssertThrowsError(try CubeSpFile(data: Data("<x/>".utf8))) { XCTAssertEqual(.malformed, $0 as? CubeSpFile.SpError) }
    }
}
