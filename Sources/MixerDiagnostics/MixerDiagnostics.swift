// Mixer Check's diagnostics (#71): the checks that tell a person whether their phone, tablet or Mac and their Mixer
// will record together, and why not. Every check's logic, its result types and its fakes live here, with no platform
// audio or network frameworks, so all of it builds and tests on Linux. The Apple adapters live in their own module.
//
// Reason codes in these results are stable strings for the report and the app; the app turns them into words.
