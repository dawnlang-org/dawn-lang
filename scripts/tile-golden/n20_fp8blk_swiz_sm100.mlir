cuda_tile.module @m {
  entry @n20_fp8blk_swiz_sm100(%arg0: tile<ptr<f8E4M3FN>>, %arg1: tile<ptr<f8E4M3FN>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<bf16>>) optimization_hints=<sm_100 = {num_cta_in_cga = 2}> {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5 = constant <i32: 32> : tile<i32>
    %6 = divi %2, %5 signed : tile<i32>
    %7 = constant <i32: 4> : tile<i32>
    %8 = muli %6, %7 : tile<i32>
    %9 = remi %2, %5 signed : tile<i32>
    %10 = constant <i32: 4> : tile<i32>
    %11 = remi %9, %10 signed : tile<i32>
    %12 = addi %8, %11 : tile<i32>
    %13 = divi %9, %10 signed : tile<i32>
    %14 = constant <f32: 0.0> : tile<256x128xf32>
    %15 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %16 = offset %15, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %17 = make_tensor_view %16, shape = [1024, 1024], strides = [1024, 1] : tensor_view<1024x1024xbf16, strides=[1024, 1]>
    %18 = make_partition_view %17 : partition_view<tile=(256x128), tensor_view<1024x1024xbf16, strides=[1024, 1]>, dim_map=[0, 1]>
    %19 = constant <i32: 4> : tile<i32>
    %20 = constant <i32: 1> : tile<i32>
    %21 = for %22 in (%1 to %19, step %20) : tile<i32> iter_values(%23 = %14) -> (tile<256x128xf32>) {
      %24 = assume div_by<16>, %arg0 : tile<ptr<f8E4M3FN>>
      %25 = make_tensor_view %24, shape = [1024, 512], strides = [512, 1] : tensor_view<1024x512xf8E4M3FN, strides=[512, 1]>
      %26 = make_partition_view %25 : partition_view<tile=(256x128), padding_value = zero, tensor_view<1024x512xf8E4M3FN, strides=[512, 1]>, dim_map=[0, 1]>
      %27, %28 = load_view_tko weak %26[%12, %22] token=%0 : partition_view<tile=(256x128), padding_value = zero, tensor_view<1024x512xf8E4M3FN, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<256x128xf8E4M3FN>, token
      %29 = assume div_by<16>, %arg1 : tile<ptr<f8E4M3FN>>
      %30 = make_tensor_view %29, shape = [512, 1024], strides = [1024, 1] : tensor_view<512x1024xf8E4M3FN, strides=[1024, 1]>
      %31 = make_partition_view %30 : partition_view<tile=(128x128), padding_value = zero, tensor_view<512x1024xf8E4M3FN, strides=[1024, 1]>, dim_map=[0, 1]>
      %32, %33 = load_view_tko weak %31[%22, %13] token=%0 : partition_view<tile=(128x128), padding_value = zero, tensor_view<512x1024xf8E4M3FN, strides=[1024, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<128x128xf8E4M3FN>, token
      %34 = assume div_by<16>, %arg2 : tile<ptr<f32>>
      %35 = make_tensor_view %34, shape = [1024, 4], strides = [4, 1] : tensor_view<1024x4xf32, strides=[4, 1]>
      %36 = make_partition_view %35 : partition_view<tile=(256x1), padding_value = zero, tensor_view<1024x4xf32, strides=[4, 1]>, dim_map=[0, 1]>
      %37, %38 = load_view_tko weak %36[%12, %22] token=%0 : partition_view<tile=(256x1), padding_value = zero, tensor_view<1024x4xf32, strides=[4, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<256x1xf32>, token
      %39 = assume div_by<16>, %arg3 : tile<ptr<f32>>
      %40 = make_tensor_view %39, shape = [4, 8], strides = [8, 1] : tensor_view<4x8xf32, strides=[8, 1]>
      %41 = make_partition_view %40 : partition_view<tile=(1x1), padding_value = zero, tensor_view<4x8xf32, strides=[8, 1]>, dim_map=[0, 1]>
      %42, %43 = load_view_tko weak %41[%22, %13] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<4x8xf32, strides=[8, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
      %44 = mmaf %27, %32, %14 : tile<256x128xf8E4M3FN>, tile<128x128xf8E4M3FN>, tile<256x128xf32>
      %45 = broadcast %42 : tile<1x1xf32> -> tile<256x1xf32>
      %46 = mulf %37, %45 rounding<nearest_even> : tile<256x1xf32>
      %47 = broadcast %46 : tile<256x1xf32> -> tile<256x128xf32>
      %48 = fma %44, %47, %23 rounding<nearest_even> : tile<256x128xf32>
      continue %48 : tile<256x128xf32>
    }
    %49 = ftof %21 rounding<nearest_even> : tile<256x128xf32> -> tile<256x128xbf16>
    %50 = store_view_tko weak %49, %18[%12, %13] token=%0 : tile<256x128xbf16>, partition_view<tile=(256x128), tensor_view<1024x1024xbf16, strides=[1024, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
