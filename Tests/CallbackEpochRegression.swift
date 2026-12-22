@main
struct CallbackEpochRegression {
    static func main() {
        var selected = CallbackEpoch()
        var page = CallbackEpoch()
        let a = selected.value
        let a1 = page.value
        selected.invalidate() // A -> B
        selected.invalidate() // B -> A
        precondition(selected.value != a && page.value == a1)
        let returnedToA = selected.value
        page.invalidate() // A1 -> A2
        precondition(page.value != a1 && selected.value == returnedToA)
        let recreated = CallbackEpoch()
        precondition(recreated.value != page.value)
    }
}
