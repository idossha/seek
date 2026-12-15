<script setup lang="ts">
import { withBase } from 'vitepress'
</script>

<template>
  <!-- Seek's mark: a typed letter and the caret after it. public/mark.svg is written by
       scripts/icon.sh from app/Resources/icon.svg, the same source as the app icon. -->
  <img :src="withBase('/mark.svg')" alt="" width="22" height="22" />
</template>
