<script setup lang="ts">
// §8.4's key table for the manual, from data/product.json (scripts/extract.mjs reads Keys.swift).
import product from '../../../data/product.json'
const props = defineProps<{ group?: string }>()
const rows = product.keys.filter((k) => !props.group || k.group === props.group)
</script>

<template>
  <div class="table-wrap">
    <table>
      <thead><tr><th>Key</th><th>What it does</th></tr></thead>
      <tbody><tr v-for="k in rows" :key="k.keys"><td><kbd>{{ k.keys }}</kbd></td><td>{{ k.does }}</td></tr></tbody>
    </table>
  </div>
</template>
