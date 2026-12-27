import Foundation

struct BatchProgress {
    let count:Int
    var done = 0, failed = 0, percent = 0
    var active:Bool
    var complete:Bool { count > 0 && done == count && failed == 0 && !active }
    init(ids:Set<Int>,pending:Int,errors:Int,pages:[Int:(Int,Int,Int)]) {
        count = ids.count
        active = pending > 0
        failed = errors
        var fraction = 0.0
        for id in ids {
            guard let (loaded,total,bad) = pages[id],total > 0 else { continue }
            if loaded == total { done += 1 }
            if bad > 0 { failed += 1 }
            if loaded+bad < total { active = true }
            fraction += Double(loaded)/Double(total)
        }
        percent = complete ? 100 : min(99,Int(fraction*100/Double(max(1,count))))
    }
}
#if BATCH_TESTS
@main enum BatchChecks {
    static func main() {
        let ids:Set<Int> = [2,3,7]
        let partial = BatchProgress(ids:ids,pending:1,errors:0,pages:[2:(10,10,0),3:(5,10,0)])
        precondition(partial.percent == 50 && !partial.complete && partial.active)
        let failed = BatchProgress(ids:ids,pending:0,errors:0,pages:[2:(10,10,0),7:(1,1,0),3:(9,10,1)])
        precondition(!failed.complete && !failed.active && failed.failed == 1)
        precondition(!BatchProgress(ids:ids,pending:0,errors:1,pages:[2:(1,1,0),7:(1,1,0)]).complete)
        let finished = BatchProgress(ids:ids,pending:0,errors:0,pages:[2:(10,10,0),7:(1,1,0),3:(10,10,0)])
        precondition(finished.complete && finished.percent == 100 && finished.done == 3)
        precondition(!BatchProgress(ids:[],pending:0,errors:0,pages:[:]).complete)
        print("Batch checks passed")
    }
}
#endif
