import AVKit
import JavaScriptCore
import SwiftUI
import UIKit
import WebKit

@MainActor
enum LocalSmoke {
    static func run(studio: NativeStudio,library: LocalLibrary,controller: StudioController) async {
        let folder = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        var checks: [String] = []
        func require(_ value: @autoclosure () -> Bool,_ message: String) throws {
            guard value() else { throw LocalError(message) }; checks.append(message)
        }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<9000 {
                if condition() { return }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            throw LocalError("Timed out. Last error: "+studio.error)
        }
        func stage(_ name: String) async throws {
            try Data(name.utf8).write(to:folder.appendingPathComponent("stage.txt"),options:.atomic)
            for _ in 0..<120 {
                if (try? String(contentsOf:folder.appendingPathComponent("captured.txt"))) == name { break }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            try await Task.sleep(nanoseconds:150_000_000)
        }
        func nodes(_ root: UIView) -> [UIView] { [root]+root.subviews.flatMap(nodes) }
        do {
            try await wait { studio.engine.ready && studio.state["project"] is JSON }
            try require(!nodes(controller.view).contains { $0 is WKWebView },"UI contains no WKWebView")
            _ = await studio.request("draft/leave")
            try await stage("home")
            // Imported through the same library path as the native album picker.
            let source = Bundle.main.url(forResource:"test-fixture",withExtension:"jpg")!
            let draft = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
            let provider = NSItemProvider(contentsOf:source)!
            let asset = try await library.importPhoto(provider,draft:draft)
            // Retain the album's draft identity so imported media and manifests share their folder.
            studio.engine.context.evaluateScript("globalThis.__fixtureAsset="+String(decoding:try JSONSerialization.data(withJSONObject:asset),as:UTF8.self))
            // The picker is replaced only at the external PhotoKit boundary for deterministic automation.
            studio.engine.context.evaluateScript("""
                globalThis.__realPost = nousCutNative.postMessage;
                nousCutNative.postMessage = body => body.operation === 'selectPhotos' ? Promise.resolve({assets:[__fixtureAsset],assetIds:[__fixtureAsset.id,__fixtureAsset.id,__fixtureAsset.id],failed:0,confirmed:true}) : __realPost(body);
                """)
            // Move the fixture into the folder allocated by the normal photos route.
            let fixtureFolder = try library.draftFolder(draft)
            let realSend = studio.engine.context.objectForKeyedSubscript("__send")!
            let photoBoundary: @convention(block) (String,Int) -> Void = { payload,id in
                guard let message = try? JSONSerialization.jsonObject(with:Data(payload.utf8)) as? JSON,
                      text(message["operation"]) == "save",
                      let manifest = message["library"] as? JSON,
                      let current = jsonItems(manifest["drafts"]).last,
                      !jsonItems(current["assets"]).isEmpty,
                      let destination = try? library.draftFolder(text(current["id"])) else {
                    realSend.call(withArguments:[payload,id]); return
                }
                try? FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
                for file in (try? FileManager.default.contentsOfDirectory(at:fixtureFolder,includingPropertiesForKeys:nil)) ?? [] {
                    let target = destination.appendingPathComponent(file.lastPathComponent)
                    if !FileManager.default.fileExists(atPath:target.path) { try? FileManager.default.copyItem(at:file,to:target) }
                }
                realSend.call(withArguments:[payload,id])
            }
            studio.engine.context.setObject(photoBoundary,forKeyedSubscript:"__send" as NSString)
            await studio.photos(new:true)
            try require(studio.shots.count == 3,"Repeated asset selection creates three timeline instances")
            try require(Set(studio.shots.map { text($0["id"]) }).count == 3,"Repeated selections have independent shot IDs")
            for shot in studio.shots {
                let reply = try await studio.engine.call("manual",["draftId":studio.draftID,"version":studio.version,"name":"edit_shot","args":["shot_id":text(shot["id"]),"duration":0.8]])
                if let state = reply["state"] as? JSON { studio.accept(state) }
            }
            await studio.renderPreview()
            try await wait { studio.player.currentItem?.status == .readyToPlay }
            studio.mode = "自由剪辑"
            studio.selectedID = studio.shots.first.map { text($0["id"]) } ?? ""
            studio.seek(0); studio.player.play()
            try await Task.sleep(nanoseconds:650_000_000)
            try require(studio.player.currentTime().seconds > 0.2,"Native AVPlayer advances during playback")
            studio.player.pause()
            try await stage("free")
            let originalCount = studio.shots.count
            _ = await studio.manual("split_shot",["shot_id":studio.selectedID,"at":0.4])
            try require(studio.shots.count == originalCount+1,"Manual split updates the live timeline")
            _ = await studio.request("undo")
            try require(studio.shots.count == originalCount,"Undo restores the prior timeline")
            _ = await studio.edit(["duration":0.6,"volume":60,"filter":"warm"])
            try require(number(studio.selected?["duration"]) == 600 && text(studio.selected?["filter"]) == "warm","Selected-shot tools persist their parameters")
            let order = studio.shots.map { text($0["id"]) }
            await studio.swap(order[0],order[2])
            try require(text(studio.shots[0]["id"]) == order[2],"Dragging reorders free-edit timeline shots")
            studio.sheet = "tools"; try await stage("tools"); studio.sheet = nil
            try await Task.sleep(nanoseconds:500_000_000)
            studio.mode = "对话剪辑"
            try await stage("ai")
            let views = nodes(controller.view)
            let frameBefore = views.first { $0 is NativePlayer.Surface }.map { $0.convert($0.bounds,to:controller.view) }
            let field = views.compactMap { $0 as? UITextView }.first { $0.isEditable }
            field?.becomeFirstResponder()
            try await stage("keyboard")
            let frameAfter = nodes(controller.view).first { $0 is NativePlayer.Surface }.map { $0.convert($0.bounds,to:controller.view) }
            try require(field?.isFirstResponder == true && frameBefore == frameAfter,"Keyboard keeps the native preview geometry stable")
            controller.view.endEditing(true)
            _ = await studio.request("config",["endpoint":"https://fixture.invalid/v1","edit":"fixture-model"])
            studio.engine.context.evaluateScript("""
                globalThis.nousCutProviderFetch = async (url,options) => {
                    const message = JSON.parse(JSON.parse(options.body).messages.at(-1).content);
                    const calls = message.request.includes('用户回答')
                        ? [{type:'function',function:{name:'edit_shot',arguments:JSON.stringify({shot_id:message.project.shots[0].id,zoom:1.15})}}]
                        : [{type:'function',function:{name:'ask_user',arguments:JSON.stringify({question:'你想放大哪个镜头？',options:message.project.shots.map((shot,index)=>({shot_id:shot.id,label:'第 '+(index+1)+' 段'}))})}}];
                    await new Promise(resolve=>setTimeout(resolve,2500));
                    return {ok:true,status:200,json:async()=>({choices:[{message:{tool_calls:calls}}]})};
                };
                """)
            for shot in studio.shots {
                let reply = try await studio.engine.call("manual",["draftId":studio.draftID,"version":studio.version,"name":"edit_shot","args":["shot_id":text(shot["id"]),"duration":0.25]])
                if let state = reply["state"] as? JSON { studio.accept(state) }
            }
            await studio.renderPreview()
            studio.selectedID = ""; studio.input = "把画面放大一点"
            await studio.send()
            try await wait { studio.processing }
            try await stage("processing")
            try await wait { text(studio.job?["status"]) == "question" }
            try await stage("question")
            let pending = studio.job!
            let preservedID = text(studio.shots.last!["id"])
            studio.selectedID = preservedID
            _ = await studio.edit(["volume":37])
            studio.selectedID = ""
            await studio.updateJob(pending,action:"answer",option:"1")
            try await wait { studio.trial?["url"] is String }
            try await stage("trial")
            studio.sheet = "trial"; try await stage("trial-review"); studio.sheet = nil
            await studio.decide("apply")
            try require(studio.trial == nil && number(studio.shots[0]["zoom"]) == 1.15,"AI clarification, trial rendering and approval update the project")
            try require(number(studio.shots.first { text($0["id"]) == preservedID }?["volume"]) == 37,"Trial approval preserves concurrent manual edits on other fields")
            try await wait { studio.player.currentItem?.status == .readyToPlay }
            studio.sheet = "export"; try await stage("export"); studio.sheet = nil
            try await Task.sleep(nanoseconds:400_000_000)
            let result = await studio.request("export",["settings":["resolution":480,"fps":24,"bitrate":"recommended","hdr":false,"enhance":false]])
            let output = studio.file(text(result?["url"]))
            try require(output != nil && FileManager.default.fileExists(atPath:output!.path),"Export creates a real playable file")
            let id = studio.draftID
            _ = await studio.request("draft/name",["id":id,"name":"海岸旅行"])
            studio.leave(); studio.tab = "草稿箱"; await studio.refresh()
            try await stage("drafts")
            _ = await studio.request("draft/delete",["id":id]); await studio.refresh()
            try require(studio.drafts.first { text($0["id"]) == id }?["deletedAt"] is String,"Deleting a draft moves it into recently deleted")
            studio.sheet = "trash"; try await stage("trash"); studio.sheet = nil
            _ = await studio.request("draft/restore",["id":id]); await studio.open(id)
            try require(text((studio.state["draft"] as? JSON)?["name"]) == "海岸旅行","Restoring and reopening preserves the project name and content")
            studio.sheet = "help"; try await stage("help"); studio.sheet = nil
            studio.sheet = "settings"; try await stage("settings"); studio.sheet = nil
            try require(!nodes(controller.view).contains { $0 is WKWebView },"Completed editing flow stays in native views")
            try JSONSerialization.data(withJSONObject:["pass":true,"checks":checks,"export":output?.path ?? ""],options:.prettyPrinted).write(to:folder.appendingPathComponent("result.json"))
            try await stage("complete")
        } catch {
            try? JSONSerialization.data(withJSONObject:["pass":false,"checks":checks,"error":error.localizedDescription],options:.prettyPrinted).write(to:folder.appendingPathComponent("result.json"))
            try? await stage("failed")
        }
    }
}
