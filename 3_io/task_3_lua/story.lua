-- Сюжет квеста. Файл загружается движком quest.lua в пустом окружении,
-- поэтому здесь можно только описывать данные и вернуть таблицу.
--
-- Поля сцены:
--   text    - текст сцены;
--   give    - предметы, которые игрок получает при первом посещении;
--   choices - варианты: text (текст), go (следующая сцена),
--             need (нужен предмет), hide_if (вариант скрыт, если предмет уже есть);
--   ending  - true для концовки, title - название концовки.

return {
  title = "The Lighthouse Keeper's Secret",
  start = "shore",

  scenes = {
    shore = {
      text = "You wake up on a cold sandy shore. A storm has passed. To the north stands an old\n" ..
             "lighthouse, its lamp dark. To the east you see the roofs of a fishing village.\n" ..
             "A small wrecked boat lies nearby.",
      choices = {
        { text = "Search the wrecked boat", go = "boat" },
        { text = "Walk to the village", go = "village" },
        { text = "Go to the lighthouse", go = "lighthouse_door" },
      },
    },

    boat = {
      text = "The boat is half full of water. Under a bench you find a long coil of rope.",
      give = { "rope" },
      choices = {
        { text = "Push the boat into the sea and sail away", go = "ending_sail" },
        { text = "Return to the shore", go = "shore" },
      },
    },

    village = {
      text = "The village is quiet. Smoke rises from the tavern chimney. At the edge of the\n" ..
             "village there is a small cottage with a lantern sign above the door.",
      choices = {
        { text = "Enter the tavern", go = "tavern" },
        { text = "Knock at the cottage", go = "cottage" },
        { text = "Go back to the shore", go = "shore" },
      },
    },

    tavern = {
      text = "Fishermen sit around a table, playing dice. The barkeeper whispers: \"The keeper\n" ..
             "has not lit the lamp for a week. He trusts only those who carry light.\"",
      choices = {
        { text = "Join the dice game", go = "dice", hide_if = "coin" },
        { text = "Leave the tavern", go = "village" },
      },
    },

    dice = {
      text = "Luck is on your side! You win an old silver coin.",
      give = { "coin" },
      choices = {
        { text = "Return to the tavern hall", go = "tavern" },
      },
    },

    cottage = {
      text = "An old woman opens the door. \"A lantern? I could sell you one... for silver.\"",
      choices = {
        { text = "Give her the silver coin", go = "cottage_trade", need = "coin", hide_if = "lantern" },
        { text = "Say goodbye", go = "village" },
      },
    },

    cottage_trade = {
      text = "She takes the coin and hands you a brass lantern. \"Mind the stairs in the tower.\"",
      give = { "lantern" },
      choices = {
        { text = "Go back to the village", go = "village" },
      },
    },

    lighthouse_door = {
      text = "The heavy door of the lighthouse is locked. High above there is an open window.",
      choices = {
        { text = "Unlock the door with the key", go = "tower", need = "key" },
        { text = "Throw the rope up and climb to the window", go = "window", need = "rope" },
        { text = "Knock at the door", go = "keeper" },
        { text = "Return to the shore", go = "shore" },
      },
    },

    keeper = {
      text = "A tired old man opens a small hatch. \"Go away. The sea took my son, I will not\n" ..
             "light the lamp again.\"",
      choices = {
        { text = "Show him the burning lantern", go = "keeper_trust", need = "lantern", hide_if = "key" },
        { text = "Step back", go = "lighthouse_door" },
      },
    },

    keeper_trust = {
      text = "The keeper looks at the flame for a long time. \"Light... Fine. Take the key\n" ..
             "and do what I could not.\"",
      give = { "key" },
      choices = {
        { text = "Go back to the door", go = "lighthouse_door" },
      },
    },

    window = {
      text = "You climb through the window into the pitch-black stairwell of the tower.",
      choices = {
        { text = "Light your lantern", go = "tower", need = "lantern" },
        { text = "Feel your way up the stairs in the dark", go = "ending_fall" },
      },
    },

    tower = {
      text = "You reach the lamp room at the top. The great lens is covered with dust. Behind\n" ..
             "it you notice an iron chest with the keeper's savings.",
      choices = {
        { text = "Clean the lens and light the beacon", go = "ending_hero" },
        { text = "Take the chest and slip away", go = "ending_greed" },
      },
    },

    ending_hero = {
      ending = true,
      title = "The Beacon",
      text = "The beam cuts through the night. Out at sea a lost fishing boat turns toward the\n" ..
             "harbour. Among the rescued fishermen is the keeper's son.",
    },

    ending_greed = {
      ending = true,
      title = "Heavy Pockets",
      text = "You run off with the chest. That night two boats break on the rocks near the dark\n" ..
             "lighthouse. The silver never feels light in your hands again.",
    },

    ending_fall = {
      ending = true,
      title = "In the Dark",
      text = "A step is missing. You fall and wake up hours later, bruised, outside the tower.\n" ..
             "The lamp stays dark tonight.",
    },

    ending_sail = {
      ending = true,
      title = "Away from the Shore",
      text = "You push the leaking boat into the waves and row away. The lighthouse fades behind\n" ..
             "you - its secret stays unsolved.",
    },
  },
}
