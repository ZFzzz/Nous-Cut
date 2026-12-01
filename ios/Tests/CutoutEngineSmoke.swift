import Foundation
import CoreImage

@main
enum CutoutEngineSmoke {
    static func main() throws {
        let context = CIContext()
        let extent = CGRect(x:0,y:0,width:100,height:100)
        func pixel(_ image: CIImage,_ x: Int,_ y: Int) -> [UInt8] {
            var output = [UInt8](repeating:0,count:4)
            context.render(image,toBitmap:&output,rowBytes:4,bounds:CGRect(x:x,y:y,width:1,height:1),format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB())
            return output
        }
        func require(_ condition: Bool,_ message: String) throws {
            if !condition { throw CutoutFailure(message:message) }
            print("PASS "+message)
        }
        let source = CIImage(color:CIColor(red:1,green:1,blue:1)).cropped(to:extent)
        let stroke: [String:Any] = ["mode":"keep","size":20.0,"hardness":1.0,"points":[["x":50.0,"y":50.0]]]
        let keep = try CutoutEngine(settings:["mode":"custom","base":"empty","feather":0.0,"strokes":[stroke]]).apply(source)
        try require(pixel(keep,50,50)[3] > 250,"brush preserves painted foreground")
        try require(pixel(keep,5,5)[3] < 5,"brush removes unselected background")
        let erase: [String:Any] = ["mode":"remove","size":20.0,"hardness":1.0,"points":[["x":20.0,"y":30.0],["x":80.0,"y":30.0]]]
        let removed = try CutoutEngine(settings:["mode":"custom","base":"full","feather":0.0,"strokes":[erase]]).apply(source)
        try require(pixel(removed,50,70)[3] < 5,"erase strokes map top-left canvas coordinates correctly")
        try require(pixel(removed,50,30)[3] > 250,"erase preserves pixels outside its stroke")
        let green = CIImage(color:CIColor(red:0,green:1,blue:0)).cropped(to:extent)
        let scene = source.cropped(to:CGRect(x:35,y:35,width:30,height:30)).composited(over:green)
        let keyed = try CutoutEngine(settings:["mode":"chroma","key_color":"#00ff00","tolerance":0.16,"softness":0.08,"spill":0.5]).apply(scene)
        try require(pixel(keyed,5,5)[3] < 5,"green screen becomes transparent")
        try require(pixel(keyed,50,50)[3] > 250,"chroma key preserves foreground")
        let unchanged = try CutoutEngine(settings:["mode":"none"]).apply(scene)
        try require(pixel(unchanged,5,5)[3] > 250,"disabling cutout restores the original image")
    }
}
