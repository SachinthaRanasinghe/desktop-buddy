import Foundation

/// Everything the buddy can say. Kept short and friendly.
enum MessageCatalog {
    static let lines: [BuddyMoment: [String]] = [
        .welcomeBack: [
            "Hey! Welcome back!",
            "There you are! I missed you.",
            "Oh hi! Ready when you are.",
            "Welcome back! Let's keep going.",
        ],
        .focusStarted: [
            "Let's get things done!",
            "Focus mode on. I've got your back.",
            "Okay, deep work time. You can do this!",
            "Let's make this one count.",
        ],
        .focusCompleted: [
            "Look at you! Amazing work!",
            "Session complete! That was great.",
            "Boom! Another focus session done.",
            "You stayed focused the whole time. Proud of you!",
        ],
        .focusStoppedEarly: [
            "No worries, every minute counts.",
            "That's okay! We'll go again soon.",
        ],
        .taskCompleted: [
            "WE DID IT!",
            "Task done! High five!",
            "One less thing to worry about!",
            "Yes! Checked off!",
        ],
        .allTasksDone: [
            "Every task done! You're unstoppable!",
            "List cleared! Time to celebrate!",
        ],
        .longWork: [
            "You've been working hard. Take a little break?",
            "Maybe stretch for a minute? I'll wait.",
            "Time for some water and a quick stretch?",
        ],
        .inactive: [
            "Everything okay? I'm still here!",
            "I'll keep your seat warm.",
            "Taking a breather? Good idea.",
        ],
        .appSwitched: [
            "Ooh, what are we doing now?",
            "New window! Exciting.",
            "Hmm, what's this?",
        ],
        .breakStarted: [
            "Break time! I'll grab a coffee.",
            "Rest your eyes. You earned it.",
            "Stretch, breathe, relax.",
        ],
        .breakOver: [
            "Break's over. Ready for another round?",
            "Feeling refreshed? Let's go!",
        ],
        .greeting: [
            "Hi! I'm Bimo.",
            "Bimo here! Hanging around.",
            "Hello! Let's have a good day.",
        ],
        .poke: [
            "Hehe, that tickles!",
            "Hi there!",
            "Beep boop!",
            "You poked me!",
            "I'm here, I'm here!",
        ],
        .encouragement: [
            "You're doing great!",
            "Small steps add up.",
            "I believe in you!",
            "Keep going, you've got this!",
        ],
        .dragged: [
            "Wheee!",
            "Whoa, where are we going?",
            "Boing! Back on my logo.",
        ],
    ]
}
